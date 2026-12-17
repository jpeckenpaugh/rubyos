# Asks the host page around RubyOS (web/desktop.js) to open a URL in a new
# tab. Without a host page (a native or emulated boot with no browser), the
# link is copied to the clipboard and shown in a toast instead.
module OpenURL
  OPENING = 'Opening in a new tab…'.freeze
  NOT_A_LINK = 'That is not a web link'.freeze

  # host_link: HostLink or nil; in_browser: whether a page told us its
  # address (ShareLink.in_browser?); url: the http/https address to open.
  # Answers the message to show in the app.
  def self.open(host_link, in_browser, url)
    text = url.to_s
    return NOT_A_LINK unless HostLink.valid_open_url?(text)

    return OPENING if in_browser && !host_link.nil? && host_link.open_url?(text)

    Clipboard.text = text
    note = "Link copied: #{text}"
    RubyOS.wm.notify(note) if defined?(RubyOS) && RubyOS.wm
    note
  end
end
