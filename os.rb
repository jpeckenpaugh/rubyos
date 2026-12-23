# RubyOS: the kernel's Ruby. Drivers, the scheduler, the window system and
# the apps are all Ruby, compiled by Spinel. The Terminal's irb is Fluxpinel,
# an interpreter in the same image and on the same heap.
require_relative 'fluxpinel'
require_relative 'lib/hw'
require_relative 'lib/rtc'
require_relative 'lib/acpi'
require_relative 'lib/timer'
require_relative 'lib/gfx'
require_relative 'lib/screen'
require_relative 'lib/input'
require_relative 'lib/usb/usb_memory'
require_relative 'lib/usb/xhci_rings'
require_relative 'lib/usb/xhci_pci'
require_relative 'lib/usb/xhci'
require_relative 'lib/usb/usb_device'
require_relative 'lib/usb/usb_hid'
require_relative 'lib/usb/usb_hub'
require_relative 'lib/usb/usb'
require_relative 'lib/sched'
require_relative 'lib/program'
require_relative 'lib/disk'
if RUBY_PLATFORM.start_with?('aarch64') && defined?(AARCH64) && AARCH64 && defined?(LINUX_AARCH64) && LINUX_AARCH64
  require_relative 'lib/linux'
end
require_relative 'lib/ata'
require_relative 'lib/ahci'
require_relative 'lib/nvme'
require_relative 'lib/rubyfs'
require_relative 'lib/files'
require_relative 'lib/network_card'
require_relative 'lib/rtl8139'
require_relative 'lib/e1000'
require_relative 'lib/rtl8169'
if RUBY_PLATFORM.start_with?('aarch64') && defined?(AARCH64) && AARCH64 && !(defined?(LINUX_AARCH64) && LINUX_AARCH64)
  require_relative 'lib/virtio'
end
require_relative 'lib/net/bytes'
require_relative 'lib/net/network'
require_relative 'lib/net/tcp'
require_relative 'lib/net/operation'
require_relative 'lib/net/dhcp'
require_relative 'lib/net/dns'
require_relative 'lib/net/ping'
require_relative 'lib/net/ntp'
require_relative 'lib/net/http'
require_relative 'lib/net/capture'
require_relative 'lib/net/dissect'
require_relative 'lib/net/dissect_detail'
require_relative 'lib/app'
require_relative 'lib/clipboard'
require_relative 'lib/ui'
require_relative 'lib/live'
require_relative 'lib/wallpaper'
require_relative 'lib/host_link'
require_relative 'lib/wm'
require_relative 'lib/wm_personal'
require_relative 'lib/wallpapers'
require_relative 'lib/preferences'
require_relative 'lib/xray_data'
require_relative 'lib/graph_map_data'
require_relative 'apps/registry'

module RubyOS
  VERSION = '0.3.3'.freeze

  def self.wm = @wm
  def self.sched = @sched
  def self.files = @files
  def self.net = @net

  # who gets what puts prints (the app that ran the code); nil: the serial log
  def self.stdout_sink = @sink

  def self.stdout_sink=(app)
    @sink = app
  end

  # every app that can be launched (including games behind Lodolite Games)
  def self.all_app_names = InstalledApps.names

  # the compiled apps, then the live apps the user installed; the games in the
  # Lodolite Games launcher are left out of the top-level menu and desktop
  def self.app_names
    InstalledApps.names.reject { |name| Apps::GROUPED_IN_LAUNCHER.include?(name) }
  end

  # the same without Welcome, which is in the start menu only
  def self.desktop_names = app_names.reject { |name| name == 'Welcome' }

  # one instance of each app, for its icon and title
  def self.sample(name)
    @samples ||= {}
    @samples[name] ||= InstalledApps.make(name)
  end

  # an installed app changed: its icon is made anew
  def self.forget_sample(name)
    @samples ||= {}
    @samples.delete(name)
  end

  def self.launch(name)
    app = InstalledApps.make(name)
    if app
      @wm.open(app)
    else
      @wm.notify("No app called #{name}")
    end
    app
  end

  # opens the file in a new window of the app
  def self.open_file(app_name, file_name)
    app = launch(app_name)
    app&.open_file(file_name)
    app
  end

  # saves what the disk does not have yet, then has the keyboard controller (or
  # the chipset) reset the CPU
  def self.reboot
    @wm.windows.each { |win| win.app.closed } # apps save what they hold
    @files.flush
    if RUBY_PLATFORM.start_with?('aarch64') && defined?(AARCH64) && AARCH64 && defined?(LINUX_AARCH64) && LINUX_AARCH64
      HW.hw_reboot
      return
    end
    HW.hw_outb(0x64, 0xFE)
    HW.hw_outb(0xCF9, 0x02) # a PC without that controller: the chipset's reset register
    HW.hw_outb(0xCF9, 0x06)
  end

  # Fluxpinel starts first and then calls this: the kernel's entry
  def self.main(_args)
    SystemTimer.start # the interrupt controllers and 100 ticks a second (lib/timer.rb)
    Serial.log 'RubyOS: kernel up'

    width = HW.hw_viewport_width
    height = HW.hw_viewport_height
    Screen.open(width, height)
    Gfx.mobile = Screen.width <= 480
    Serial.log "screen: #{Screen.kind}; memory: #{HW.hw_stat(0) >> 20} MB in #{HW.hw_stat(3)} pieces"
    @host_link = HostLink.new(Screen.mailbox, Screen.width, Screen.height)
    @sched = Scheduler.new
    @files = FileStore.new(RubyFS.new(Disk.find))
    @net = Network.new(NetworkCard.find)
    Serial.log(@net.present? ? "net: #{@net.card_name}, #{MacAddress.text(@net.mac)}" : 'net: no network card')
    Usb.start # keyboards and mice on USB, for PCs without PS/2 ones
    t = HW.hw_ticks
    @wm = WM.new(Screen.width, Screen.height, Screen.origin, @host_link)
    HW.hw_outb(0xA1, 0xEF) # IRQ 12, the mouse
    Serial.log "RubyOS: desktop painted in #{(HW.hw_ticks - t) * 10} ms"
    Wallpapers.keep_default(@wm.wallpaper)
    Preferences.load
    Welcome.greet
    @sched.spawn('desktop') { desktop_task }
    @sched.spawn('disk') { @files.write_behind }
    @sched.spawn('net') { @net.run } if @net.present?
    @sched.run
  end

  def self.desktop_task
    frames = 0
    loop do
      if defined?(LinuxHal)
        pending = LinuxHal.hw_resize_pending
        if pending != 0 && LinuxHal.hw_resize_apply != 0
          new_w = HW.hw_viewport_width
          new_h = HW.hw_viewport_height
          if Screen.resize(new_w, new_h)
            Gfx.mobile = Screen.width <= 480
            @wm.resize(Screen.width, Screen.height)
            Wallpapers.keep_default(@wm.wallpaper)
            Wallpapers.choose(Wallpapers.current) unless Wallpapers.current == Wallpapers::DEFAULT
            Serial.log "RubyOS: resized to #{Screen.width}x#{Screen.height}"
          end
        end
      end
      @wm.frame
      ShareLink.arrive if ShareLink.pending? # the page told its address (apps/share_link.rb)
      frames += 1
      if frames == 1
        Serial.log 'RubyOS: first frame'
        @host_link.stage = HostLink::DESKTOP_UP
      end
      Fiber.yield
    end
  end
end
