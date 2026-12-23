# Where the desktop is drawn. Two kinds of screen:
#
# - The Bochs display interface of QEMU's, VirtualBox's and the browser
#   port's graphics cards: RubyOS sets the mode itself, exactly the desktop's
#   size, and the video memory is the card's first memory region. The
#   browser's mailbox (HostLink) follows the visible screen there.
# - The framebuffer the firmware set up, which GRUB reports in the multiboot
#   info (boot.S asks for 1280x720, 32 bits a pixel): UEFI's on a modern PC,
#   or a VBE mode under a BIOS. Its mode is whatever the firmware has. A
#   larger screen shows the desktop in its middle, black around it; on a
#   smaller one the desktop shrinks to the screen (1024x768 gives a 1024x720
#   desktop), and apps that need more room than that are cut off.
#
# The Bochs interface wins when both are there: on a virtual machine it
# gives exactly 1280x720, and the page around QEMU finds the mailbox.
module Screen
  # what HW.hw_boot_info answers for each n (kernel.c, read_boot_info)
  ADDRESS = 0
  PITCH = 1
  WIDTH = 2
  HEIGHT = 3
  BITS = 4
  RED_POSITION = 5
  GREEN_POSITION = 7
  BLUE_POSITION = 9

  # graphics cards with the Bochs interface: QEMU, VirtualBox, VMware's as VirtualBox has it
  BOCHS_VENDORS = [0x1234, 0x80EE, 0x15AD].freeze
  BOCHS_INDEX = 0x1CE
  BOCHS_DATA = 0x1CF
  BLACK = 0

  @origin = 0
  @width = 0
  @height = 0
  @mailbox = 0
  @kind = ''

  # the address of the desktop's top left pixel, and the desktop's size
  def self.origin = @origin
  def self.width = @width
  def self.height = @height
  # where HostLink keeps its mailbox
  def self.mailbox = @mailbox
  # what the serial log says about the screen
  def self.kind = @kind

  # Sets up the screen for a desktop of width x height (fewer on a smaller
  # firmware screen; Screen.width and Screen.height say how many).
  def self.open(width, height)
    Serial.log "screen: the firmware's #{firmware_description}"
    bochs = bochs?
    if !bochs && firmware_framebuffer?
      use_firmware_framebuffer(width, height)
    else
      use_bochs(width, height, bochs)
    end
  end

  # The Bochs interface: only asked on cards known to have it, since its
  # ports may mean something else on a real PC. Its id register reads 0xB0C0
  # to 0xB0C5.
  def self.bochs?
    return false unless virtual_card?(PCI.find_class(PCI::DISPLAY))

    HW.hw_outw(BOCHS_INDEX, 0)
    (HW.hw_inw(BOCHS_DATA) & 0xFFF0) == 0xB0C0
  end

  # a graphics card of QEMU's, VirtualBox's or the browser port's, whose first
  # memory region is its video memory
  def self.virtual_card?(card) = card >= 0 && BOCHS_VENDORS.include?(PCI.read(card, 0) & 0xFFFF)

  # a framebuffer RubyOS can draw on: 32 bits a pixel, blue or red in the lowest byte
  def self.firmware_framebuffer?
    return false if info(ADDRESS) == 0 || info(BITS) != 32 || info(GREEN_POSITION) != 8

    standard_order? || swapped_order?
  end

  def self.info(field) = HW.hw_boot_info(field)

  # what GRUB said about the firmware's framebuffer, for the serial log
  def self.firmware_description
    return 'framebuffer: none' if info(ADDRESS) == 0

    format('framebuffer: %dx%d, %d bits, pitch %d, at 0x%x, red/green/blue at bits %d/%d/%d',
           info(WIDTH), info(HEIGHT), info(BITS), info(PITCH), info(ADDRESS),
           info(RED_POSITION), info(GREEN_POSITION), info(BLUE_POSITION))
  end

  def self.standard_order? = info(RED_POSITION) == 16 && info(BLUE_POSITION) == 0
  def self.swapped_order? = info(RED_POSITION) == 0 && info(BLUE_POSITION) == 16

  # Today's way on a virtual machine, and the last resort: without a firmware
  # framebuffer (QEMU's -kernel, the browser) the display card's memory. Only
  # a virtual machine's card: the memory regions of any other (virtio-gpu, a
  # PC's graphics card without a firmware framebuffer) may be smaller than
  # the screen or hold registers, and writing a screen there broke the disk
  # controller behind them in QEMU.
  def self.use_bochs(width, height, bochs)
    bytes = (width * height * 4) + HostLink::SIZE
    card = PCI.find_class(PCI::DISPLAY)
    return draw_unseen(width, height, bytes) unless virtual_card?(card)

    base = HW.hw_map_screen(PCI.memory_bar(card), bytes) # the browser port's card has no address: any will do
    Display.mode(width, height)
    Display.layout(width * 4, false)
    @origin = base
    @width = width
    @height = height
    @mailbox = base + (width * height * 4)
    @kind = bochs ? "Bochs display interface, #{width}x#{height}" : 'a virtual display card without the Bochs interface'
  end

  # No screen at all: the desktop is drawn into memory that nobody shows,
  # rather than over the kernel at address 0. The system still runs.
  def self.draw_unseen(width, height, bytes)
    Display.layout(width * 4, false)
    @origin = HW.hw_dma(bytes)
    @width = width
    @height = height
    @mailbox = @origin + (width * height * 4)
    @kind = 'none found, drawing into memory'
  end

  def self.use_firmware_framebuffer(width, height)
    screen_w = info(WIDTH)
    screen_h = info(HEIGHT)
    pitch = info(PITCH)
    base = HW.hw_map_screen(info(ADDRESS), pitch * screen_h)
    return draw_unseen(width, height, (width * height * 4) + HostLink::SIZE) if base == 0 # at 1 TB or above

    Display.layout(pitch, swapped_order?)
    blacken(base, pitch * screen_h)
    @width = [width, screen_w].min
    @height = [height, screen_h].min
    @origin = base + (((screen_h - @height) / 2) * pitch) + (((screen_w - @width) / 2) * 4)
    @mailbox = HW.hw_dma(HostLink::SIZE) # nobody reads it here, but HostLink wants a place
    @kind = "firmware framebuffer, #{screen_w}x#{screen_h}, pitch #{pitch}, desktop #{@width}x#{@height}"
  end

  # The host changed the framebuffer mode (Linux userspace target): map the
  # new buffer and fit the desktop to it. Returns false when the mapping fails.
  def self.resize(width, height)
    screen_w = info(WIDTH)
    screen_h = info(HEIGHT)
    pitch = info(PITCH)
    return false if screen_w <= 0 || screen_h <= 0 || pitch <= 0

    base = HW.hw_map_screen(info(ADDRESS), pitch * screen_h)
    return false if base == 0

    Display.layout(pitch, swapped_order?)
    blacken(base, pitch * screen_h)
    @width = [width, screen_w].min
    @height = [height, screen_h].min
    @origin = base + (((screen_h - @height) / 2) * pitch) + (((screen_w - @width) / 2) * 4)
    @kind = "firmware framebuffer, #{screen_w}x#{screen_h}, pitch #{pitch}, desktop #{@width}x#{@height}"
    true
  end

  # the whole screen black: what the firmware left there shows around the desktop otherwise
  def self.blacken(base, bytes)
    address = base
    last = base + bytes
    while address + 8 <= last
      HW.hw_poke64(address, BLACK)
      address += 8
    end
    HW.hw_poke32(address, BLACK) if address < last
  end
end
