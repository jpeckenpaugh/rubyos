# Share links: a Ruby program in the page's address.
#
#   https://example.org/rubyos/?app=Music#code=cHV0cyAxICsgMQ&name=sum.rb
#
# In the browser the page tells RubyOS its address once the desktop is up
# (HostLink, kind ADDRESS). `app` opens an app; `code` is a program, as Base64
# of its UTF-8 bytes (lib/base64url.rb), which opens in Code under `name`.
# Code's Share button goes the other way: it builds such a link and copies it,
# and the page passes what RubyOS copies on to the visitor's clipboard.
#
# A link is someone else's program, and the visitor's files may be on a disk
# that persists. So the program is never run from here (the visitor reads it
# and presses F5), and it is never saved from here: it opens as an unsaved
# text, under a name no file has yet.
require_relative '../lib/base64url'

module ShareLink
  ADDRESS_BYTES = 96 * 1024 # of an address from the host; a longer one is refused
  FINISHED = 0xFF           # the count of the event that ends an address
  DEFAULT_NAME = 'shared.rb'.freeze
  NAME_BYTES = 40           # RubyFS takes 48: room for the number of free_name
  NOT_IN_A_BROWSER = 'Share links need RubyOS in the browser'.freeze

  @incoming = +'' # the address the host is sending
  @address = +''  # the one that has arrived whole
  @pending = false
  @page = +''     # the page's address without ?query and #fragment; '' when no page told us
  @arrivals = 0

  # ---- from the host ----

  # One event of HostLink: a count of 0 begins an address, FINISHED ends it,
  # 1 to 6 are that many bytes of it, the first in the highest of six bytes.
  # Accepts either (count, six_bytes) on 64-bit hosts or (count, high, low)
  # so 32-bit targets (wasm32) never shift past 32 bits.
  def self.receive(count, high_or_six, low = nil)
    if count == 0
      @incoming = +''
    elsif count == FINISHED
      @address = @incoming.force_encoding('UTF-8')
      @incoming = +''
      @pending = true
    elsif @incoming.bytesize <= ADDRESS_BYTES
      count.times do |index|
        byte = if low.nil?
                 (high_or_six >> (40 - (index * 8))) & 0xFF
               elsif index < 2
                 (high_or_six >> ((1 - index) * 8)) & 0xFF
               else
                 (low >> ((5 - index) * 8)) & 0xFF
               end
        @incoming << byte.chr
      end
    end
  end

  def self.pending? = @pending

  # Acts on the address that has arrived; the desktop task calls it between frames.
  def self.arrive
    @pending = false
    address = @address
    @page = page_of(address)
    @arrivals += 1
    Serial.log "share: the page is #{@page}"
    return RubyOS.wm.notify('This link is too long for RubyOS') if address.bytesize > ADDRESS_BYTES

    # the address arrives again when its #fragment changes: the app is opened once
    open_app(parameter(address, 'app'), address) if @arrivals == 1
    code = parameter(address, 'code')
    open_program(code, parameter(address, 'name')) unless code.empty?
  end

  # ---- the address ----

  # what is before ?query and #fragment
  def self.page_of(address)
    query = address.index('?') || address.length
    fragment = address.index('#') || address.length
    address[0, [query, fragment].min]
  end

  # the value of key=value in the query or the fragment, decoded; '' when it is not there
  def self.parameter(address, key)
    pairs = address[page_of(address).length, address.length].to_s.tr('?#', '&&').split('&')
    pairs.each do |pair|
      equals = pair.index('=')
      next unless equals

      return percent_decoded(pair[equals + 1, pair.length].to_s) if pair[0, equals] == key
    end
    ''
  end

  # %41 is A. A + stays a +: Base64 may have one.
  def self.percent_decoded(text)
    decoded = +''
    index = 0
    while index < text.bytesize
      byte = text.getbyte(index)
      if byte == 37 && index + 2 < text.bytesize && hex?(text.getbyte(index + 1)) && hex?(text.getbyte(index + 2))
        byte = text.byteslice(index + 1, 2).to_i(16)
        index += 2
      end
      decoded << byte.chr
      index += 1
    end
    decoded.force_encoding('UTF-8')
  end

  # is the byte one of 0-9, A-F, a-f
  def self.hex?(byte) = byte.between?(48, 57) || byte.between?(65, 70) || byte.between?(97, 102)

  # ---- ?app=Name ----

  # "System Monitor" is also system-monitor, System%20Monitor and systemmonitor
  def self.open_app(wanted, address = '')
    return if wanted.empty?

    Apps::NAMES.each do |name|
      next unless letters(name) == letters(wanted)

      Serial.log "share: the link opens #{name}"
      app = RubyOS.launch(name)
      focus_xray(app, parameter(address, 'xray')) if name == 'X-ray' && app
      return nil
    end
    RubyOS.wm.notify('This link asks for an app RubyOS does not have')
  end

  # ?app=X-ray&xray=Checkers selects that class and opens the map on its community.
  def self.focus_xray(app, label)
    return if label.empty?
    return unless app.focus_class_map(label)

    Serial.log "share: X-ray shows #{label} on the map"
  end

  def self.letters(text)
    kept = +''
    text.downcase.each_char { |char| kept << char if char.between?('a', 'z') || char.between?('0', '9') }
    kept
  end

  # ---- #code=... ----

  # Opens the program of a link in a new Code window. It is not run.
  def self.open_program(encoded, wanted_name)
    text = Base64Url.valid?(encoded) ? plain_text(Base64Url.decode(encoded)) : ''
    return RubyOS.wm.notify('The program in this link could not be read') if text.empty? || !utf8?(text)

    name = file_name(wanted_name)
    files = RubyOS.files
    if files.exist?(name) && files.read(name) == text
      Serial.log "share: #{name} is the file of that name"
      RubyOS.open_file('Code', name)
      return RubyOS.wm.notify("The link's program is your file #{name}")
    end

    name = free_name(name)
    Serial.log "share: opened #{name} from the link, #{text.bytesize} bytes, not run, not saved"
    code = Code.new
    RubyOS.wm.open(code)
    code.open_shared(name, text)
    RubyOS.wm.notify("Opened #{name} from the link. It has not been run.")
  end

  # The text as RubyOS keeps text: lines end with a line feed, a tab is two
  # spaces, and other control characters are left out.
  def self.plain_text(text)
    plain = +''
    size = text.bytesize
    index = 0
    while index < size
      byte = text.getbyte(index)
      index += 1
      if byte == 13
        plain << "\n" unless index < size && text.getbyte(index) == 10
      elsif byte == 9
        plain << '  '
      elsif byte == 10 || (byte >= 32 && byte != 127)
        plain << byte.chr
      end
    end
    plain.force_encoding('UTF-8')
  end

  # Is every character a well-formed UTF-8 sequence? (The first byte says how
  # many follow. Overlong forms and surrogates are let through: they draw as
  # '?', and the bytes stay as they came.)
  def self.utf8?(text)
    size = text.bytesize
    index = 0
    while index < size
      following = utf8_following(text.getbyte(index))
      return false if following < 0 || index + following >= size

      following.times do |offset|
        return false unless text.getbyte(index + 1 + offset) & 0xC0 == 0x80
      end
      index += following + 1
    end
    true
  end

  # how many bytes follow this first byte of a character; -1 when it cannot be a first byte
  def self.utf8_following(lead)
    if lead < 0x80 then 0
    elsif lead.between?(0xC2, 0xDF) then 1
    elsif lead.between?(0xE0, 0xEF) then 2
    elsif lead.between?(0xF0, 0xF4) then 3
    else
      -1
    end
  end

  # The name a link asks for, reduced to letters, digits, '.', '_' and '-'
  # (no leading dots): nothing in it can mean anything to a file system.
  def self.file_name(wanted)
    name = +''
    wanted.each_char do |char|
      next if name.bytesize >= NAME_BYTES || (name.empty? && char == '.')

      plain = char.between?('a', 'z') || char.between?('A', 'Z') || char.between?('0', '9')
      name << char if plain || '._-'.include?(char)
    end
    name.empty? ? DEFAULT_NAME.dup : name
  end

  # the name itself when no file has it, or sum2.rb, sum3.rb... for sum.rb
  def self.free_name(name)
    return name unless RubyOS.files.exist?(name)

    dot = name.rindex('.') || name.length
    number = 2
    number += 1 while RubyOS.files.exist?("#{name[0, dot]}#{number}#{name[dot, name.length]}")
    "#{name[0, dot]}#{number}#{name[dot, name.length]}"
  end

  # ---- Code's Share ----

  def self.in_browser? = !@page.empty?

  # the address that opens this text in Code
  def self.link(name, text) = "#{@page}#code=#{Base64Url.encode(text)}&name=#{file_name(name)}"

  # Copies the link to the clipboard, which the page passes on to the
  # visitor's own. Answers what to tell the user.
  def self.copy(name, text)
    return NOT_IN_A_BROWSER unless in_browser?
    return 'Nothing to share: the text is empty' if text.empty?

    address = link(name, text)
    # the page reads what RubyOS copies from HostLink's COPIED_BYTES
    over = address.bytesize - HostLink::COPIED_BYTES
    return "Too long to share: the link is #{over} bytes over the #{HostLink::COPIED_BYTES} that fit" if over > 0

    Clipboard.text = address
    Serial.log "share: copied a link to #{name}, #{address.bytesize} bytes"
    "Link to #{name} copied (#{address.bytesize} characters): paste it anywhere"
  end
end
