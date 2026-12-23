# The network: what goes over the card, up to UDP ports and TCP connections.
# Ethernet frames carry ARP (who has this address?) and IPv4 packets, and
# those carry ICMP (ping), UDP and TCP. RubyOS.net is the one Network.
#
# Nothing here waits. The `net` task calls poll every time the scheduler
# comes around: it takes what the card received and gives every operation
# in progress (lib/net/operation.rb: a DNS lookup, a ping, an HTTP request)
# and every TCP connection a step.

# a packet that waits until ARP has found its next hop's card
class HeldPacket
  attr_reader :next_hop, :packet

  def initialize(next_hop, packet)
    @next_hop = next_hop
    @packet = packet
  end
end

class UdpDatagram
  attr_reader :source, :source_port, :payload

  def initialize(source, source_port, payload)
    @source = source
    @source_port = source_port
    @payload = payload
  end
end

# One of our UDP ports: what arrives for it waits here until it is taken.
class UdpSocket
  KEPT_DATAGRAMS = 16

  attr_reader :port

  def initialize(network, port)
    @network = network
    @port = port
    @received = []
  end

  def send_to(destination, destination_port, payload)
    @network.send_udp(@port, destination, destination_port, payload)
  end

  def deliver(datagram)
    @received << datagram if @received.size < KEPT_DATAGRAMS
  end

  def waiting? = !@received.empty?
  def take = @received.shift
  def close = @network.close_udp(@port)
end

class Network
  ETHERNET_HEADER = 14
  TYPE_IPV4 = 0x0800
  TYPE_ARP = 0x0806

  ARP_BYTES = 28
  ARP_REQUEST = 1
  ARP_REPLY = 2
  UNKNOWN_MAC = [0, 0, 0, 0, 0, 0].freeze
  HELD_PACKETS = 16

  IP_HEADER = 20
  DO_NOT_FRAGMENT = 0x4000
  FRAGMENT_BITS = 0x3FFF # more fragments follow, or this is not the first
  HOPS = 64
  ICMP = 1
  TCP = 6
  UDP = 17

  ECHO_REPLY = 0
  ECHO_REQUEST = 8
  ECHO_DATA_BYTES = 32

  UDP_HEADER = 8
  TCP_HEADER = 20

  FRAMES_PER_TURN = 32
  FIRST_FREE_PORT = 49_152
  LAST_PORT = 65_535

  # address, netmask, gateway and dns_server are IPv4 addresses (0: not known yet);
  # names is what DNS has answered so far; capture is the packet inspector's tap (lib/net/capture.rb)
  attr_reader :address, :netmask, :gateway, :dns_server, :frames_in, :frames_out, :names, :capture

  def initialize(card)
    @card = card
    @address = IPv4::NONE
    @netmask = IPv4::NONE
    @gateway = IPv4::NONE
    @dns_server = IPv4::NONE
    @neighbors = {} # address => the card it is on, learned by ARP
    @held = []
    @sockets = {}
    @connections = []
    @operations = []
    @pings = []
    @names = {}
    @next_port = FIRST_FREE_PORT
    @next_packet_id = 1
    @frames_in = 0
    @frames_out = 0
    @capture = PacketCapture.new
  end

  def present? = @card ? @card.present? : false
  def card_name = @card ? @card.name : 'none'
  def up? = @address != IPv4::NONE
  def mac = @card ? @card.mac : [0, 0, 0, 0, 0, 0]

  def configure(address, netmask, gateway, dns_server)
    @address = address
    @netmask = netmask
    @gateway = gateway
    @dns_server = dns_server
  end

  # the net task: asks for an address, then keeps the network going
  def run
    start(DhcpClient.new(self))
    loop do
      poll
      Fiber.yield
    end
  end

  # takes an operation into its care: it gets a step on every poll until it is done
  def start(operation)
    @operations << operation
    operation
  end

  def poll
    return unless @card

    FRAMES_PER_TURN.times do
      frame = @card.receive
      break if frame.empty?

      @frames_in += 1
      @capture.record(false, frame) if @capture.recording?
      handle_frame(frame)
    end
    @connections.each(&:step)
    @connections.reject!(&:gone?)
    @operations.each(&:step)
    @operations.reject!(&:done?)
  end

  # For a program with nothing else to do, like a line typed at the prompt:
  # waits until the operation is done. An interpreted task lets the others
  # run meanwhile (the net task keeps the network going); elsewhere the
  # network is kept going from here and the desktop stands still.
  def wait_for(operation)
    until operation.done?
      if RubyOS.sched.in_interpreted_task?
        Fiber.yield
      else
        poll
        HW.hw_hlt
      end
    end
    operation
  end

  # the text of a web page, for the prompt: fetch("http://wttr.in/Tokyo?format=3")
  def fetch(url)
    request = wait_for(start(HttpRequest.new(self, url)))
    raise IOError, request.error if request.failed?

    request.body
  end

  def next_port
    port = @next_port
    @next_port = port == LAST_PORT ? FIRST_FREE_PORT : port + 1
    port
  end

  # ---- UDP ----

  def open_udp(port)
    socket = UdpSocket.new(self, port)
    @sockets[port] = socket
    socket
  end

  def close_udp(port)
    @sockets.delete(port)
  end

  def send_udp(source_port, destination, destination_port, payload)
    segment = []
    NetBytes.push16(segment, source_port)
    NetBytes.push16(segment, destination_port)
    NetBytes.push16(segment, UDP_HEADER + payload.size)
    NetBytes.push16(segment, 0)
    segment.concat(payload)
    checksum = transport_checksum(UDP, destination, segment)
    checksum = 0xFFFF if checksum == 0 # 0 would mean "no checksum"
    segment[6] = checksum >> 8
    segment[7] = checksum & 0xFF
    send_ip(UDP, destination, segment)
  end

  # ---- TCP ----

  def connect(remote, remote_port)
    connection = TcpConnection.new(self, next_port, remote, remote_port)
    @connections << connection
    connection.open
    connection
  end

  def send_tcp(connection, sequence, flags, options, payload)
    segment = []
    NetBytes.push16(segment, connection.local_port)
    NetBytes.push16(segment, connection.remote_port)
    NetBytes.push32(segment, sequence)
    NetBytes.push32(segment, connection.receive_next)
    segment << (((TCP_HEADER + options.size) / 4) << 4)
    segment << flags
    NetBytes.push16(segment, TcpConnection::WINDOW)
    NetBytes.push32(segment, 0) # checksum, and no urgent data
    segment.concat(options)
    segment.concat(payload)
    checksum = transport_checksum(TCP, connection.remote, segment)
    segment[16] = checksum >> 8
    segment[17] = checksum & 0xFF
    send_ip(TCP, connection.remote, segment)
  end

  # ---- ping ----

  def watch_echoes(ping)
    @pings << ping
  end

  def unwatch_echoes(ping)
    @pings.delete(ping)
  end

  def send_echo(destination, identifier, sequence)
    message = [ECHO_REQUEST, 0, 0, 0]
    NetBytes.push16(message, identifier)
    NetBytes.push16(message, sequence)
    ECHO_DATA_BYTES.times { |index| message << (0x61 + (index % 26)) }
    put_icmp_checksum(message)
    send_ip(ICMP, destination, message)
  end

  private

  # ---- Ethernet ----

  def handle_frame(frame)
    return if frame.size < ETHERNET_HEADER

    case NetBytes.u16(frame, 12)
    when TYPE_ARP then handle_arp(frame)
    when TYPE_IPV4 then handle_ip(frame)
    end
  end

  def send_frame(destination_mac, type, payload)
    return unless @card

    frame = destination_mac + mac
    NetBytes.push16(frame, type)
    frame.concat(payload)
    @card.transmit(frame)
    @frames_out += 1
    @capture.record(true, frame) if @capture.recording?
  end

  # ---- ARP: which card has this address? ----

  def handle_arp(frame)
    return if frame.size < ETHERNET_HEADER + ARP_BYTES

    sender_mac = frame[22, 6]
    sender = NetBytes.u32(frame, 28)
    learn(sender, sender_mac)
    asked_for_us = NetBytes.u16(frame, 20) == ARP_REQUEST && up? && NetBytes.u32(frame, 38) == @address
    send_arp(ARP_REPLY, sender_mac, sender) if asked_for_us
  end

  def learn(address, card_mac)
    return if address == IPv4::NONE

    @neighbors[address] = card_mac
    ready = @held.select { |held| held.next_hop == address }
    @held.reject! { |held| held.next_hop == address }
    ready.each { |held| send_frame(card_mac, TYPE_IPV4, held.packet) }
  end

  def send_arp(operation, target_mac, target)
    packet = []
    NetBytes.push16(packet, 1) # Ethernet
    NetBytes.push16(packet, TYPE_IPV4)
    packet << 6
    packet << 4
    NetBytes.push16(packet, operation)
    packet.concat(mac)
    NetBytes.push32(packet, @address)
    packet.concat(target_mac)
    NetBytes.push32(packet, target)
    send_frame(operation == ARP_REQUEST ? MacAddress::BROADCAST : target_mac, TYPE_ARP, packet)
  end

  # ---- IPv4 ----

  def send_ip(protocol, destination, payload)
    packet = [0x45, 0] # version 4, a header of five words
    NetBytes.push16(packet, IP_HEADER + payload.size)
    NetBytes.push16(packet, @next_packet_id)
    @next_packet_id = (@next_packet_id + 1) & 0xFFFF
    NetBytes.push16(packet, DO_NOT_FRAGMENT)
    packet << HOPS
    packet << protocol
    NetBytes.push16(packet, 0)
    NetBytes.push32(packet, @address)
    NetBytes.push32(packet, destination)
    checksum = NetBytes.checksum(NetBytes.sum(packet, 0, IP_HEADER, 0))
    packet[10] = checksum >> 8
    packet[11] = checksum & 0xFF
    packet.concat(payload)
    send_to_hop(next_hop(destination), packet)
  end

  # the destination itself when it is on our network, else the gateway
  def next_hop(destination)
    return destination if destination == IPv4::BROADCAST || !up?

    (destination & @netmask) == (@address & @netmask) ? destination : @gateway
  end

  def send_to_hop(hop, packet)
    return send_frame(MacAddress::BROADCAST, TYPE_IPV4, packet) if hop == IPv4::BROADCAST
    return send_frame(@neighbors[hop], TYPE_IPV4, packet) if @neighbors.key?(hop)

    @held.shift if @held.size >= HELD_PACKETS
    @held << HeldPacket.new(hop, packet)
    send_arp(ARP_REQUEST, UNKNOWN_MAC, hop)
  end

  def handle_ip(frame)
    return if frame.size < ETHERNET_HEADER + IP_HEADER || frame[ETHERNET_HEADER] >> 4 != 4

    header = (frame[ETHERNET_HEADER] & 0x0F) * 4
    total = NetBytes.u16(frame, ETHERNET_HEADER + 2)
    return if total < header || ETHERNET_HEADER + total > frame.size
    return if NetBytes.u16(frame, ETHERNET_HEADER + 6) & FRAGMENT_BITS != 0
    return unless for_us?(NetBytes.u32(frame, ETHERNET_HEADER + 16))

    source = NetBytes.u32(frame, ETHERNET_HEADER + 12)
    start = ETHERNET_HEADER + header
    length = total - header
    case frame[ETHERNET_HEADER + 9]
    when ICMP then handle_icmp(frame, start, length, source)
    when UDP then handle_udp(frame, start, length, source)
    when TCP then handle_tcp(frame, start, length, source)
    end
  end

  # before we have an address every packet may be the answer that brings one
  def for_us?(destination)
    return true if !up? || destination == @address || destination == IPv4::BROADCAST

    destination == (@address | (@netmask ^ 0xFFFFFFFF))
  end

  def transport_checksum(protocol, destination, segment)
    pseudo_header = (@address >> 16) + (@address & 0xFFFF) + (destination >> 16) + (destination & 0xFFFF) +
                    protocol + segment.size
    NetBytes.checksum(NetBytes.sum(segment, 0, segment.size, pseudo_header))
  end

  # ---- ICMP: answers pings, and hears the answers to ours ----

  def handle_icmp(frame, start, length, source)
    return if length < 8

    case frame[start]
    when ECHO_REQUEST
      reply = frame[start, length]
      reply[0] = ECHO_REPLY
      put_icmp_checksum(reply)
      send_ip(ICMP, source, reply)
    when ECHO_REPLY
      identifier = NetBytes.u16(frame, start + 4)
      sequence = NetBytes.u16(frame, start + 6)
      @pings.each { |ping| ping.answered(identifier, sequence) }
    end
  end

  def put_icmp_checksum(message)
    message[2] = 0
    message[3] = 0
    checksum = NetBytes.checksum(NetBytes.sum(message, 0, message.size, 0))
    message[2] = checksum >> 8
    message[3] = checksum & 0xFF
  end

  def handle_udp(frame, start, length, source)
    return if length < UDP_HEADER

    datagram_length = NetBytes.u16(frame, start + 4)
    port = NetBytes.u16(frame, start + 2)
    return if datagram_length < UDP_HEADER || datagram_length > length || !@sockets.key?(port)

    payload = frame[start + UDP_HEADER, datagram_length - UDP_HEADER]
    @sockets[port].deliver(UdpDatagram.new(source, NetBytes.u16(frame, start), payload))
  end

  def handle_tcp(frame, start, length, source)
    return if length < TCP_HEADER

    header = (frame[start + 12] >> 4) * 4
    return if header < TCP_HEADER || header > length

    source_port = NetBytes.u16(frame, start)
    port = NetBytes.u16(frame, start + 2)
    payload = frame[start + header, length - header]
    @connections.each do |connection|
      next unless connection.serves?(port, source, source_port)

      connection.segment(NetBytes.u32(frame, start + 4), NetBytes.u32(frame, start + 8),
                         frame[start + 13], NetBytes.u16(frame, start + 14), payload)
    end
  end
end
