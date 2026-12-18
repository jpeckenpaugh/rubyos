# Tests of the guest-to-host open-URL channel (lib/host_link.rb,
# lib/open_url.rb) on Ruby 3.4:
#   ruby test/open_url_test.rb
require 'minitest/autorun'

# A byte-addressed stand-in for the kernel's MMIO pokes/peeks.
module HW
  class << self
    attr_accessor :memory
  end

  def self.hw_poke8(address, value)
    @memory[address] = value & 0xFF
  end

  def self.hw_peek8(address)
    @memory[address] || 0
  end

  def self.hw_poke32(address, value)
    value &= 0xFFFFFFFF
    4.times { |index| @memory[address + index] = (value >> (index * 8)) & 0xFF }
  end

  def self.hw_peek32(address)
    value = 0
    4.times { |index| value |= (@memory[address + index] || 0) << (index * 8) }
    value
  end
end

require_relative '../lib/clipboard'
require_relative '../lib/host_link'
require_relative '../lib/open_url'

module RubyOS
  class << self
    attr_accessor :wm
  end
end

class OpenUrlTest < Minitest::Test
  FRAME = [2, 2].freeze
  EXPLORE = 'https://theseus.livive.net/'.freeze
  SOURCE = 'https://github.com/jpeckenpaugh/theseus-livive-net'.freeze

  class FakeWM
    attr_reader :toasts

    def initialize
      @toasts = []
    end

    def notify(text) = @toasts << text
  end

  def setup
    @base = FRAME[0] * FRAME[1] * 4
    HW.memory = Array.new(@base + HostLink::SIZE, 0)
    @link = HostLink.new(0, FRAME[0], FRAME[1])
    Clipboard.text = +''
    RubyOS.wm = FakeWM.new
  end

  def word(index)
    HW.hw_peek32(@base + (index * 4))
  end

  def url_bytes
    start = @base + HostLink::OPEN_TEXT
    bytes = []
    @link_length.times { |index| bytes << HW.hw_peek8(start + index) }
    bytes.pack('C*').force_encoding('UTF-8')
  end

  def test_mailbox_layout_has_the_open_url_area_after_the_copied_text
    assert_equal 0, word(0) ^ HostLink::SIGNATURE
    assert_equal 9, HostLink::OPEN_REQUESTS
    assert_equal 10, HostLink::OPEN_LENGTH
    assert_equal 2112, HostLink::COPIED_TEXT
    assert_equal 16 * 1024, HostLink::COPIED_BYTES
    assert_equal HostLink::COPIED_TEXT + HostLink::COPIED_BYTES, HostLink::OPEN_TEXT
    assert_equal 1024, HostLink::OPEN_BYTES
    assert_equal HostLink::OPEN_TEXT + HostLink::OPEN_BYTES, HostLink::SIZE
    assert_equal 0, word(HostLink::OPEN_REQUESTS)
    assert_equal 0, word(HostLink::OPEN_LENGTH)
  end

  def test_desktop_js_matches_the_mailbox_words_and_opens_a_new_tab
    script = File.read(File.expand_path('../web/desktop.js', __dir__))
    assert_includes script, 'const OPEN_REQUESTS = 9;'
    assert_includes script, 'const OPEN_LENGTH = 10;'
    assert_includes script, 'const COPIED_CAPACITY = 16 * 1024;'
    assert_includes script, 'const OPEN_TEXT = COPIED_TEXT + (COPIED_CAPACITY / 4);'
    assert_includes script, 'const OPEN_BYTES = 1024;'
    assert_includes script, "window.open(url, '_blank', 'noopener,noreferrer')"
    assert_includes script, 'openRequestedUrl();'
  end

  def test_open_url_validates_plain_http_and_https_addresses
    assert HostLink.valid_open_url?('http://example.org/x')
    assert HostLink.valid_open_url?('https://theseus.livive.net/')
    refute HostLink.valid_open_url?('')
    refute HostLink.valid_open_url?('ftp://example.org/')
    refute HostLink.valid_open_url?('javascript:alert(1)')
    refute HostLink.valid_open_url?('https://example.org/a b')
    refute HostLink.valid_open_url?("https://example.org/\n")
    refute HostLink.valid_open_url?("https://example.org/#{'x' * HostLink::OPEN_BYTES}")
  end

  def test_open_url_writes_the_request_for_the_host_page
    assert @link.open_url?(EXPLORE)
    @link_length = HW.hw_peek32(@base + (HostLink::OPEN_LENGTH * 4))
    assert_equal EXPLORE.bytesize, @link_length
    assert_equal EXPLORE, url_bytes
    assert_equal 1, word(HostLink::OPEN_REQUESTS)

    assert @link.open_url?(SOURCE)
    @link_length = HW.hw_peek32(@base + (HostLink::OPEN_LENGTH * 4))
    assert_equal SOURCE.bytesize, @link_length
    assert_equal SOURCE, url_bytes
    assert_equal 2, word(HostLink::OPEN_REQUESTS)
  end

  def test_bad_urls_write_nothing
    refute @link.open_url?('ftp://example.org/')
    refute @link.open_url?("https://example.org/#{'x' * HostLink::OPEN_BYTES}")
    assert_equal 0, word(HostLink::OPEN_REQUESTS)
    assert_equal 0, word(HostLink::OPEN_LENGTH)
  end

  def test_in_a_browser_the_request_goes_to_the_host_and_not_the_clipboard
    assert_equal OpenURL::OPENING, OpenURL.open(@link, true, SOURCE)
    assert_equal 1, word(HostLink::OPEN_REQUESTS)
    assert_equal '', Clipboard.text
    assert_empty RubyOS.wm.toasts
  end

  def test_without_a_browser_page_the_link_is_copied_and_notified
    note = OpenURL.open(@link, false, EXPLORE)
    assert_equal "Link copied: #{EXPLORE}", note
    assert_equal EXPLORE, Clipboard.text
    assert_equal [note], RubyOS.wm.toasts
    assert_equal 0, word(HostLink::OPEN_REQUESTS)

    Clipboard.text = +''
    RubyOS.wm = FakeWM.new
    assert_equal "Link copied: #{SOURCE}", OpenURL.open(nil, true, SOURCE)
    assert_equal SOURCE, Clipboard.text
    assert_equal ["Link copied: #{SOURCE}"], RubyOS.wm.toasts
  end

  def test_invalid_addresses_are_refused_without_copying_or_asking
    assert_equal OpenURL::NOT_A_LINK, OpenURL.open(@link, true, 'javascript:alert(1)')
    assert_equal '', Clipboard.text
    assert_empty RubyOS.wm.toasts
    assert_equal 0, word(HostLink::OPEN_REQUESTS)
  end
end
