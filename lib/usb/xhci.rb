# An xHCI USB host controller (PCI class 0C, subclass 03, interface 30): the
# USB controller of every PC since about 2012, QEMU's -device qemu-xhci and
# VirtualBox's "USB 3.0" controller. Polled: no interrupt.
#
# The controller works from memory the driver hands it: a table of device
# contexts (what it knows about each device), a command ring, an event ring
# where it answers, and a transfer ring per endpoint (lib/usb/xhci_rings.rb).
# This class sets those up and offers commands, control transfers and the
# root ports; lib/usb/usb_device.rb and lib/usb/usb.rb drive the devices.
class Xhci
  # capability registers, from the start of the controller's memory
  CAP_LENGTH = 0x00
  STRUCTURE_PARAMS_1 = 0x04
  STRUCTURE_PARAMS_2 = 0x08
  CAPABILITY_PARAMS_1 = 0x10
  DOORBELL_OFFSET = 0x14
  RUNTIME_OFFSET = 0x18

  # operational registers, after the capability registers
  COMMAND = 0x00
  STATUS = 0x04
  PAGE_SIZE = 0x08
  COMMAND_RING = 0x18
  CONTEXT_TABLE = 0x30
  CONFIGURE = 0x38
  PORTS = 0x400
  PORT_BYTES = 0x10

  RUN = 1 << 0
  RESET = 1 << 1
  HALTED = 1 << 0
  NOT_READY = 1 << 11
  CONTEXTS_64_BYTES = 1 << 2

  # interrupter 0, in the runtime registers
  INTERRUPTER = 0x20
  EVENT_TABLE_SIZE = 0x08
  EVENT_TABLE = 0x10
  EVENT_DEQUEUE = 0x18
  EVENT_HANDLER_BUSY = 1 << 3

  # a port's status and control register
  CONNECTED = 1 << 0
  ENABLED = 1 << 1
  PORT_RESET = 1 << 4
  POWERED = 1 << 9
  LINK_STATE_WRITE = 1 << 16
  RESET_DONE = 1 << 21
  CONNECT_CHANGED = 1 << 17
  CHANGE_BITS = 0x7F << 17 # writing 1 clears them

  # extended capabilities
  LEGACY_SUPPORT = 1
  SUPPORTED_PROTOCOL = 2
  BIOS_OWNED = 1 << 16
  # what Linux keeps of the legacy control register: SMIs off, events cleared
  KEEP_SMI_BITS = (0x7 << 1) | (0xFF << 5) | (0x7 << 17)
  CLEAR_SMI_EVENTS = 0x7 << 29

  # commands (TRB types)
  ENABLE_SLOT = 9
  DISABLE_SLOT = 10
  ADDRESS_DEVICE = 11
  CONFIGURE_ENDPOINT = 12
  EVALUATE_CONTEXT = 13
  RESET_ENDPOINT = 14
  SET_DEQUEUE = 16

  # transfer TRB types and flags
  NORMAL = 1
  SETUP_STAGE = 2
  DATA_STAGE = 3
  STATUS_STAGE = 4
  INTERRUPT_ON_COMPLETION = 1 << 5
  IMMEDIATE_DATA = 1 << 6
  DIRECTION_IN = 1 << 16
  NO_DATA = 0
  DATA_OUT = 2
  DATA_IN = 3

  CONTROL_ENDPOINT = 1 # its context index
  TICKS_PER_SECOND = 100
  NO_EVENT = XhciEvent.new([0, 0, 0, 0])

  attr_reader :pci_device, :context_bytes, :port_count, :buffer

  def initialize(pci_device)
    @pci_device = pci_device
    @base = 0
    @operational = 0
    @interrupter = 0
    @doorbells = 0
    @context_bytes = 32
    @port_count = 0
    @slot_count = 0
    @usb3_ports = []
    @contexts = 0
    @buffer = 0
    @commands = TrbRing.new
    @events = EventRing.new
    @waiting = [] # events that came while a command waited for its own
  end

  # for the log: where the controller sits on PCI, as "00:14.0", and what it is like
  def description
    format('%s, %d ports, %d-byte contexts, %d scratchpad pages', location, @port_count, @context_bytes,
           scratchpad_pages)
  end

  def location = format('%02x:%02x.%d', @pci_device >> 8, (@pci_device >> 3) & 31, @pci_device & 7)

  # Takes the controller from the firmware, resets it and starts it. False
  # if it does not answer or memory runs out; it is not used then.
  def started?
    return false unless @commands.allocated? && @events.allocated?

    registers = PCI.memory_region(@pci_device, 0)
    return false if registers == 0 # the firmware gave it no address

    PCI.enable(@pci_device)
    @base = HW.hw_map(registers, 0x10000)
    return false if HW.hw_peek32(@base) == 0xFFFFFFFF

    read_layout
    take_from_firmware
    XhciPci.route_ports_here(@pci_device)
    halts? && resets? && memory_ready? && runs?
  end

  # ---- commands ----

  # a new device slot, or 0
  def enable_slot
    event = command(0, 0, ENABLE_SLOT << 10)
    event.code == XhciEvent::SUCCESS ? event.slot : 0
  end

  def disable_slot(slot)
    command(0, 0, (DISABLE_SLOT << 10) | (slot << 24))
    HW.hw_poke64(@contexts + (slot * 8), 0)
  end

  # Gives the slot its device context (the controller writes it) and its USB
  # address, from the input context.
  def addressed?(slot, device_context, input_context)
    HW.hw_poke64(@contexts + (slot * 8), device_context)
    context_accepted?(ADDRESS_DEVICE, slot, input_context)
  end

  def endpoints_configured?(slot, input_context) = context_accepted?(CONFIGURE_ENDPOINT, slot, input_context)
  def context_evaluated?(slot, input_context) = context_accepted?(EVALUATE_CONTEXT, slot, input_context)

  # After an error the endpoint halts: it runs again from the ring's next
  # free TRB.
  def restart_endpoint(slot, endpoint, ring)
    command(0, 0, (RESET_ENDPOINT << 10) | (endpoint << 16) | (slot << 24))
    pointer = ring.enqueue_pointer
    command(pointer & 0xFFFFFFFF, pointer >> 32, (SET_DEQUEUE << 10) | (endpoint << 16) | (slot << 24))
  end

  # ---- transfers ----

  # A control transfer on the slot's endpoint 0: the setup packet, then
  # length bytes from or into @buffer. True if the device took it.
  def control_done?(slot, ring, request_type, request, value, index, length)
    setup_low = request_type | (request << 8) | (value << 16)
    setup_high = index | (length << 16)
    direction_in = request_type & 0x80 != 0
    stage = if length == 0 then NO_DATA
            else
              direction_in ? DATA_IN : DATA_OUT
            end
    ring.push(setup_low, setup_high, 8, (SETUP_STAGE << 10) | IMMEDIATE_DATA | (stage << 16))
    ring.push(@buffer, 0, length, (DATA_STAGE << 10) | (direction_in ? DIRECTION_IN : 0)) if length > 0
    # the status stage goes the other way than the data
    status_in = length == 0 || !direction_in
    ring.push(0, 0, 0, (STATUS_STAGE << 10) | INTERRUPT_ON_COMPLETION | (status_in ? DIRECTION_IN : 0))
    ring_doorbell(slot, CONTROL_ENDPOINT)
    event = wait_for_transfer(slot, CONTROL_ENDPOINT)
    return true if event.ok?

    restart_endpoint(slot, CONTROL_ENDPOINT, ring) if event.code != 0
    false
  end

  # Asks an interrupt IN endpoint for its next report, into buffer. The
  # answer comes as an event that poll hands on.
  def request_report(slot, endpoint, ring, buffer, length)
    ring.push(buffer, 0, length, (NORMAL << 10) | INTERRUPT_ON_COMPLETION)
    ring_doorbell(slot, endpoint)
  end

  # the events since the last call: finished transfers, ports that changed
  def poll
    events = @waiting
    @waiting = []
    events << take_event while @events.waiting?
    events
  end

  # ---- root ports (numbered from 1) ----

  def port_status(port) = HW.hw_peek32(port_register(port))
  def connected?(port) = port_status(port) & CONNECTED != 0
  # a device was plugged in or pulled out since the port was last acknowledged
  def connect_changed?(port) = port_status(port) & CONNECT_CHANGED != 0
  def usb3_port?(port) = @usb3_ports.include?(port)

  # clears what changed, so the next change makes a new event
  def acknowledge_port(port)
    status = port_status(port)
    HW.hw_poke32(port_register(port), neutral(status) | (status & CHANGE_BITS))
  end

  # Resets the device on the port (a USB 3 port enables itself). Its speed
  # (1 full, 2 low, 3 high, 4 super), or 0 if the port did not come up.
  def reset_port(port)
    unless usb3_port?(port)
      HW.hw_poke32(port_register(port), neutral(port_status(port)) | PORT_RESET)
      deadline = HW.hw_ticks + 50
      nil while port_status(port) & RESET_DONE == 0 && HW.hw_ticks < deadline
    end
    deadline = HW.hw_ticks + 50
    nil while port_status(port) & ENABLED == 0 && HW.hw_ticks < deadline
    status = port_status(port)
    acknowledge_port(port)
    status & ENABLED == 0 ? 0 : (status >> 10) & 0xF
  end

  private

  def port_register(port) = @operational + PORTS + ((port - 1) * PORT_BYTES)

  # A port's register value to write back without changing anything: the
  # bits that clear when written as 1 (enabled, the changes) are left 0.
  def neutral(status) = status & ~(ENABLED | PORT_RESET | LINK_STATE_WRITE | CHANGE_BITS) & 0xFFFFFFFF

  def read_layout
    @operational = @base + HW.hw_peek8(@base + CAP_LENGTH)
    @doorbells = @base + (HW.hw_peek32(@base + DOORBELL_OFFSET) & ~3)
    @interrupter = @base + (HW.hw_peek32(@base + RUNTIME_OFFSET) & ~0x1F) + INTERRUPTER
    params = HW.hw_peek32(@base + STRUCTURE_PARAMS_1)
    @slot_count = params & 0xFF
    @port_count = params >> 24
    @context_bytes = 64 if HW.hw_peek32(@base + CAPABILITY_PARAMS_1) & CONTEXTS_64_BYTES != 0
  end

  # The extended capabilities: a list in the controller's memory, each entry
  # an id and the distance to the next, in words.
  def each_extended_capability
    offset = (HW.hw_peek32(@base + CAPABILITY_PARAMS_1) >> 16) * 4
    count = 0
    while offset != 0 && count < 64
      header = HW.hw_peek32(@base + offset)
      yield header & 0xFF, @base + offset
      step = (header >> 8) & 0xFF
      offset = step == 0 ? 0 : offset + (step * 4)
      count += 1
    end
  end

  # The firmware may be driving the controller itself (to play a PS/2
  # keyboard for an old system). We ask for it through a semaphore and give
  # the firmware a second to let go, then switch off its SMIs. Also notes
  # which ports are USB 3 ones, from the supported protocol entries.
  def take_from_firmware
    each_extended_capability do |id, address|
      hand_over(address) if id == LEGACY_SUPPORT
      note_protocol(address) if id == SUPPORTED_PROTOCOL
    end
  end

  def hand_over(address)
    HW.hw_poke8(address + 3, 1) # the OS-owned semaphore
    deadline = HW.hw_ticks + TICKS_PER_SECOND
    nil while HW.hw_peek32(address) & BIOS_OWNED != 0 && HW.hw_ticks < deadline
    if HW.hw_peek32(address) & BIOS_OWNED != 0
      Serial.log 'usb: the firmware kept the controller; taking it anyway'
      HW.hw_poke32(address, HW.hw_peek32(address) & ~BIOS_OWNED & 0xFFFFFFFF)
    end
    control = HW.hw_peek32(address + 4)
    HW.hw_poke32(address + 4, (control & KEEP_SMI_BITS) | CLEAR_SMI_EVENTS)
  end

  def note_protocol(address)
    return if HW.hw_peek32(address) >> 24 != 3 # the USB major version

    ports = HW.hw_peek32(address + 8)
    first = ports & 0xFF
    ((ports >> 8) & 0xFF).times { |index| @usb3_ports << (first + index) }
  end

  def halts?
    HW.hw_poke32(@operational + COMMAND, HW.hw_peek32(@operational + COMMAND) & ~RUN & 0xFFFFFFFF)
    status_settles?(HALTED, HALTED, 10)
  end

  def resets?
    HW.hw_poke32(@operational + COMMAND, RESET)
    deadline = HW.hw_ticks + 2 # some Intel controllers must not be read for a millisecond
    nil while HW.hw_ticks < deadline
    deadline = HW.hw_ticks + (5 * TICKS_PER_SECOND)
    nil while HW.hw_peek32(@operational + COMMAND) & RESET != 0 && HW.hw_ticks < deadline
    status_settles?(NOT_READY, 0, 5 * TICKS_PER_SECOND)
  end

  def status_settles?(bit, wanted, ticks)
    deadline = HW.hw_ticks + ticks
    nil while HW.hw_peek32(@operational + STATUS) & bit != wanted && HW.hw_ticks < deadline
    HW.hw_peek32(@operational + STATUS) & bit == wanted
  end

  # the device context table, the firmware's scratchpad pages, the rings
  def memory_ready?
    return false if HW.hw_peek32(@operational + PAGE_SIZE) & 1 == 0 # 4 KB pages, as hw_dma's

    @contexts = HW.hw_dma((@slot_count + 1) * 8)
    @buffer = HW.hw_dma(4096)
    return false if @contexts == 0 || @buffer == 0 || !scratchpad_ready?

    HW.hw_poke32(@operational + CONFIGURE, @slot_count)
    write64(@operational + CONTEXT_TABLE, @contexts)
    write64(@operational + COMMAND_RING, @commands.dequeue_pointer)
    HW.hw_poke32(@interrupter + EVENT_TABLE_SIZE, 1)
    write64(@interrupter + EVENT_DEQUEUE, @events.base)
    write64(@interrupter + EVENT_TABLE, @events.table)
    true
  end

  # pages the controller keeps its own state in; entry 0 of the context
  # table points at their list
  def scratchpad_pages
    params = HW.hw_peek32(@base + STRUCTURE_PARAMS_2)
    (((params >> 21) & 0x1F) << 5) | ((params >> 27) & 0x1F)
  end

  def scratchpad_ready?
    pages = scratchpad_pages
    return true if pages == 0

    list = HW.hw_dma(pages * 8)
    memory = HW.hw_dma(pages * 4096)
    return false if list == 0 || memory == 0

    pages.times { |index| HW.hw_poke64(list + (index * 8), memory + (index * 4096)) }
    HW.hw_poke64(@contexts, list)
    true
  end

  def runs?
    HW.hw_poke32(@operational + COMMAND, RUN)
    return false unless status_settles?(HALTED, 0, 10)

    power_ports
    true
  end

  # ports that need power switched on get it, and 100 ms to settle
  def power_ports
    unpowered = (1..@port_count).select { |port| port_status(port) & POWERED == 0 }
    return if unpowered.empty?

    unpowered.each { |port| HW.hw_poke32(port_register(port), neutral(port_status(port)) | POWERED) }
    deadline = HW.hw_ticks + 10
    nil while HW.hw_ticks < deadline
  end

  def write64(register, value)
    HW.hw_poke32(register, value & 0xFFFFFFFF)
    HW.hw_poke32(register + 4, value >> 32)
  end

  def ring_doorbell(slot, target)
    HW.hw_poke32(@doorbells + (slot * 4), target)
  end

  def context_accepted?(type, slot, input_context)
    command(input_context & 0xFFFFFFFF, input_context >> 32, (type << 10) | (slot << 24)).code == XhciEvent::SUCCESS
  end

  # Puts a command on the ring and waits up to a second for its completion.
  # NO_EVENT (code 0) if none came.
  def command(low, high, control)
    address = @commands.push(low, high, 0, control)
    ring_doorbell(0, 0)
    deadline = HW.hw_ticks + TICKS_PER_SECOND
    while HW.hw_ticks < deadline
      next unless @events.waiting?

      event = take_event
      return event if event.type == XhciEvent::COMMAND_DONE && event.pointer == address

      @waiting << event
    end
    NO_EVENT
  end

  # The first event of the endpoint: a control transfer's status stage, or
  # the stage that failed. NO_EVENT after a second without one.
  def wait_for_transfer(slot, endpoint)
    deadline = HW.hw_ticks + TICKS_PER_SECOND
    while HW.hw_ticks < deadline
      next unless @events.waiting?

      event = take_event
      return event if event.type == XhciEvent::TRANSFER && event.slot == slot && event.endpoint == endpoint

      @waiting << event
    end
    NO_EVENT
  end

  # takes one event and tells the controller how far we have read
  def take_event
    event = @events.take
    write64(@interrupter + EVENT_DEQUEUE, @events.read_pointer | EVENT_HANDLER_BUSY)
    event
  end
end
