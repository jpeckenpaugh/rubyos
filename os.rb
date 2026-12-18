# RubyOS: the kernel's Ruby. Drivers, the scheduler, the window system and
# the apps are all Ruby, compiled by Spinel. The Terminal's irb is Fluxpinel,
# an interpreter in the same image and on the same heap.
require_relative 'fluxpinel'
require_relative 'lib/hw'
require_relative 'lib/gfx'
require_relative 'lib/input'
require_relative 'lib/sched'
require_relative 'lib/program'
require_relative 'lib/ata'
require_relative 'lib/rubyfs'
require_relative 'lib/files'
require_relative 'lib/network_card'
require_relative 'lib/wasm'
require_relative 'lib/arm'
require_relative 'lib/rtl8139'
require_relative 'lib/e1000'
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
require_relative 'lib/open_url'
require_relative 'lib/wm'
require_relative 'lib/wm_personal'
require_relative 'lib/wallpapers'
require_relative 'lib/preferences'
require_relative 'lib/xray_data'
require_relative 'apps/registry'

module RubyOS
  VERSION = '0.3'.freeze
  W = 1280
  H = 720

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

  # opens a web link in a new browser tab in the browser demo; elsewhere
  # copies it to the clipboard and says so in a toast (lib/open_url.rb)
  def self.open_url(url)
    OpenURL.open(@host_link, ShareLink.in_browser?, url)
  end

  # opens the file in a new window of the app
  def self.open_file(app_name, file_name)
    app = launch(app_name)
    app&.open_file(file_name)
    app
  end

  # saves what the disk does not have yet, then has the keyboard controller reset the CPU
  def self.reboot
    @wm.windows.each { |win| win.app.closed } # apps save what they hold
    @files.flush
    HW.hw_outb(0x64, 0xFE)
  end

  # Fluxpinel starts first and then calls this: the kernel's entry
  def self.main(_args)
    # the interrupt controllers: vectors 32+, timer, keyboard, cascade; the mouse later
    [[0x20, 0x11], [0xA0, 0x11], [0x21, 32], [0xA1, 40], [0x21, 4], [0xA1, 2],
     [0x21, 1], [0xA1, 1], [0x21, 0xF8], [0xA1, 0xFF]].each { |port, v| HW.hw_outb(port, v) }
    divisor = 1_193_182 / 100 # 100 Hz
    HW.hw_outb(0x43, 0x36)
    HW.hw_outb(0x40, divisor & 0xFF)
    HW.hw_outb(0x40, divisor >> 8)
    HW.hw_sti
    Serial.log 'RubyOS: kernel up'

    lfb = HW.hw_map(PCI.memory_bar(PCI.find_class(PCI::DISPLAY)), (W * H * 4) + HostLink::SIZE)
    Display.mode(W, H)
    @host_link = HostLink.new(lfb, W, H)
    @sched = Scheduler.new
    @files = FileStore.new(RubyFS.new(AtaDisk.new))
    @net = Network.new(NetworkCard.find)
    Serial.log(@net.present? ? "net: #{@net.card_name}, #{MacAddress.text(@net.mac)}" : 'net: no network card')
    t = HW.hw_ticks
    @wm = WM.new(W, H, lfb, @host_link)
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
