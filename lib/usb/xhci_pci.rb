# Finding xHCI controllers on PCI. A PC may have several, and they need not
# be on bus 0: AMD chipsets put theirs behind a bridge, which PCI.devices
# covers since it looks at every bus.
module XhciPci
  XHCI_CLASS = 0x0C0330 # serial bus, USB, xHCI

  # Intel's 7, 8 and 9 series chipsets start with their USB 2 ports wired to
  # the older EHCI controllers; the xHCI driver moves them over.
  SWITCHABLE = [0x1E31, 0x8C31, 0x9C31, 0x8CB1, 0x9CB1].freeze
  USB2_ROUTING = 0xD0
  USB2_ROUTABLE = 0xD4
  USB3_ENABLE = 0xD8
  USB3_ENABLEABLE = 0xDC

  # the PCI addresses of all xHCI controllers, on any bus
  def self.controllers = PCI.all_of(XHCI_CLASS)

  def self.route_ports_here(device)
    id = PCI.read(device, 0)
    return unless id & 0xFFFF == 0x8086 && SWITCHABLE.include?(id >> 16)

    PCI.write(device, USB3_ENABLE, PCI.read(device, USB3_ENABLEABLE))
    PCI.write(device, USB2_ROUTING, PCI.read(device, USB2_ROUTABLE))
  end
end
