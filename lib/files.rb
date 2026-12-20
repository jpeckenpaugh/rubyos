# The files, by name. They all live in memory, where the apps read and write
# them; with a disk (lib/ata.rb, lib/rubyfs.rb) they are read from it at boot
# and every change follows to the disk a moment later, a block at a time, from
# the 'disk' task. Without a usable disk the files are lost at power off.
#
# A class of its own and not a Hash: irb shares the kernel's objects, but gets
# a copy of a plain Hash.
class FileStore
  HELLO = <<~'RUBY'.freeze
    # Press F5 to run
    puts "Hello from RubyOS!"
    3.times { |i| puts "line #{i + 1}" }
  RUBY

  # what a new disk, or the memory without one, starts with
  DEFAULT_FILES = { 'motd' => "Welcome to RubyOS.\nEverything on this screen is drawn by Ruby.",
                    'todo' => 'write a network driver',
                    'hello.rb' => HELLO }.freeze

  def initialize(volume)
    @volume = volume
    @files = {}
    @changed = [] # names to save to the disk or to remove from it, oldest first
    @left_out = [] # names the disk had no room for
    @told_left_out = [] # those of them the user has been told about
    @notices = [] # for the desktop, once there is one
    @desktop_up = false
    load_or_start_fresh
  end

  # ---- what the apps use ----

  def [](name) = @files[name]
  # '' for a file that is not there (any more): another app may have deleted it
  def read(name) = @files[name] || ''
  def names = @files.keys.sort
  def exist?(name) = @files.key?(name)

  def []=(name, text)
    @files[name] = text
    @told_left_out.delete(name)
    changed(name)
  end

  def delete(name)
    text = @files.delete(name)
    @told_left_out.delete(name)
    changed(name)
    text
  end

  # ---- the disk ----

  # do the files survive a reboot
  def persistent? = @volume.ready?

  # are there changes the disk does not have yet
  def unsaved? = !@changed.empty? || @volume.saving?

  def disk_free_bytes = persistent? ? @volume.free_bytes : 0
  def disk_bytes = persistent? ? @volume.capacity_bytes : 0

  # where the files are, in a few words, for a status bar
  def storage
    case @volume.state
    when RubyFS::READY then "On disk, #{megabytes(@volume.free_bytes)} MB free"
    when RubyFS::NO_DISK then 'In memory, no disk'
    when RubyFS::FOREIGN then 'In memory, unknown disk'
    when RubyFS::DAMAGED then 'In memory, damaged disk'
    else 'In memory, the disk failed'
    end
  end

  # writes every change to the disk now; before a reboot
  def flush
    sync_step while unsaved?
  end

  # The body of the 'disk' task: a little disk work each time around, so the
  # desktop keeps moving while a large file is written.
  def write_behind
    @desktop_up = true
    @notices.each { |text| RubyOS.wm.notify(text) }
    loop do
      sync_step if unsaved?
      Fiber.yield
    end
  end

  # One piece of disk work: the next block of the file being saved, or the
  # start of the next change. After the last one the disk empties its cache.
  def sync_step
    if @volume.saving?
      @volume.save_step
    else
      start_next_change
    end
    return give_up_disk unless persistent?

    @volume.flush unless unsaved?
  end

  # Erases the disk, whatever is on it, and saves the files in memory to it.
  # For a disk RubyOS refused at boot. On a PC that disk may be the SSD with
  # the PC's own system on it, so the disk's model has to be typed as well
  # (from irb: files.format_disk('QEMU HARDDISK')); without it, or with
  # another one, this only says which disk it would erase.
  def format_disk(model = '')
    disk = @volume.disk
    return 'No disk to format' unless disk.present?

    label = disk.model.empty? ? disk.name : disk.model
    return "Not formatted. This erases #{disk.name} (#{label}): files.format_disk('#{label}')" if model != label

    @changed.clear
    @left_out.clear
    @told_left_out.clear
    @volume.format
    @files.each_key { |name| changed(name) }
    storage
  end

  private

  # ---- at boot ----

  def load_or_start_fresh
    started = HW.hw_ticks
    case @volume.mount
    when RubyFS::READY then @volume.formatted_now? ? start_on_new_disk : load_from_disk
    when RubyFS::NO_DISK then nil
    when RubyFS::FOREIGN then notify('Unknown disk left untouched: files stay in memory')
    when RubyFS::DAMAGED then notify('Damaged disk left untouched: files stay in memory')
    else notify('The disk does not answer: files stay in memory')
    end
    create_default_files unless persistent?
    Serial.log "files: #{storage}, #{@files.size} files, #{(HW.hw_ticks - started) * 10} ms"
  end

  def start_on_new_disk
    create_default_files
    notify('New disk formatted: files are kept from now on')
  end

  def create_default_files
    DEFAULT_FILES.each { |name, text| self[name] = text.dup }
    LiveExamples::FILES.each { |name, text| self[name] = text.dup }
  end

  def load_from_disk
    damaged = 0
    RubyFS::MAX_FILES.times do |slot|
      name = @volume.name_at(slot)
      next if name.empty?

      text = @volume.read_file(slot)
      if @volume.intact?(slot, text)
        @files[name] = text
      else
        damaged += 1
      end
    end
    if !persistent?
      @files.clear
      notify('The disk does not answer: files stay in memory')
    elsif damaged > 0
      notify("#{damaged} damaged #{damaged == 1 ? 'file' : 'files'} on the disk left out")
    end
  end

  # ---- writing behind ----

  def changed(name)
    @left_out.delete(name)
    @changed << name if persistent? && !@changed.include?(name)
  end

  def start_next_change
    name = next_change
    @changed.delete(name)
    if @files.key?(name)
      start_save(name)
    else
      @volume.remove(name)
      retry_left_out
    end
  end

  # Removals go first, so that a rename or a clean-up on a full disk makes
  # room before the new files need it.
  def next_change
    @changed.each { |name| return name unless @files.key?(name) }
    @changed[0]
  end

  # the disk gets a copy: the app may change its String while the blocks are written
  def start_save(name)
    case @volume.begin_save(name, @files[name].dup)
    when RubyFS::STARTED then nil
    when RubyFS::NO_SPACE then leave_out(name, 'Disk full')
    when RubyFS::DIRECTORY_FULL then leave_out(name, "The disk holds #{RubyFS::MAX_FILES} files")
    else notify("Name too long for the disk: #{name} is only in memory")
    end
  end

  # to try again when a removal has made room; the user hears of it once
  def leave_out(name, reason)
    @left_out << name
    return if @told_left_out.include?(name)

    @told_left_out << name
    notify("#{reason}: #{name} is only in memory")
  end

  def retry_left_out
    waiting = @left_out
    @left_out = []
    waiting.each { |name| changed(name) if @files.key?(name) }
  end

  def give_up_disk
    @changed.clear
    notify('The disk failed: files stay in memory')
  end

  def megabytes(bytes) = format('%.1f', bytes / 1_048_576.0)

  def notify(text)
    Serial.log "files: #{text}"
    if @desktop_up
      RubyOS.wm.notify(text)
    else
      @notices << text
    end
  end
end
