# A USB 2 hub (or a USB 1.1 one): keyboards with a port of their own, the
# front panel of a PC, the second half of every USB 3 hub. Its ports are
# switched and read with class requests on its control endpoint; a bitmap
# of the ports that changed comes through its interrupt endpoint.
class UsbHub
  HUB_DESCRIPTOR = 0x29
  GET_STATUS = 0
  CLEAR_FEATURE = 1
  SET_FEATURE = 3
  GET_DESCRIPTOR = 6
  TO_HUB = 0xA0 # class request to the hub, answered
  TO_PORT = 0x23 # class request to a port
  FROM_PORT = 0xA3

  # port features
  PORT_RESET = 4
  PORT_POWER = 8
  CHANGE_FEATURES = [16, 17, 18, 19, 20].freeze # connection, enable, suspend, over-current, reset

  # a port's status (low half) and what changed (high half)
  CONNECTED = 1 << 0
  ENABLED = 1 << 1
  LOW_SPEED_DEVICE = 1 << 9
  HIGH_SPEED_DEVICE = 1 << 10
  RESET_CHANGED = 1 << 20

  DEEPEST = 4 # tiers of hubs the route string has room for, under the root port

  attr_reader :pipe, :port_count

  def initialize(pipe)
    @pipe = pipe
    @port_count = 0
    @think_time = 0
    @power_wait = 0
    @used_ports = [] # ports a device was set up on
  end

  def device = @pipe.device

  # Configures the hub, powers its ports and sets up what is plugged in.
  def started?
    return false unless hub_descriptor_read? && device.configured?([@pipe.endpoint], @port_count, @think_time)

    (1..@port_count).each { |port| device.control_done?(TO_PORT, SET_FEATURE, PORT_POWER, port, 0) }
    wait(@power_wait)
    (1..@port_count).each { |port| port_changed(port) }
    @pipe.ask
    true
  end

  # a report from the interrupt endpoint: bit n says port n changed
  def report(bytes)
    (1..@port_count).each do |port|
      byte = port / 8
      port_changed(port) if byte < bytes.size && (bytes[byte] >> (port % 8)) & 1 != 0
    end
  end

  private

  def hub_descriptor_read?
    return false unless device.control_done?(TO_HUB, GET_DESCRIPTOR, HUB_DESCRIPTOR << 8, 0, 9)

    @port_count = device.byte(2).clamp(0, 15)
    # a high-speed hub's transaction translator needs 8 to 32 bit times
    @think_time = (device.word(3) >> 5) & 3
    @power_wait = (device.byte(5) * 2 / 10) + 1 # in 2 ms steps; as ticks
    true
  end

  def wait(ticks)
    deadline = HW.hw_ticks + ticks
    nil while HW.hw_ticks < deadline
  end

  def port_status(port)
    return 0 unless device.control_done?(FROM_PORT, GET_STATUS, 0, port, 4)

    device.word(0) | (device.word(2) << 16)
  end

  def clear_changes(port)
    CHANGE_FEATURES.each { |feature| device.control_done?(TO_PORT, CLEAR_FEATURE, feature, port, 0) }
  end

  # a device came or went on the port
  def port_changed(port)
    status = port_status(port)
    clear_changes(port)
    route = child_route(port)
    if status & CONNECTED == 0
      Usb.forget_below(device.controller, device.root_port, route, device.depth + 1) if @used_ports.include?(port)
      @used_ports.delete(port)
    elsif !@used_ports.include?(port)
      @used_ports << port
      plug_in(port, route)
    end
  end

  def child_route(port) = device.route | (port << (4 * device.depth))

  def plug_in(port, route)
    if device.depth + 1 > DEEPEST
      Serial.log "usb: #{device.description}: hubs nested too deep"
      return
    end
    speed = reset_port(port)
    return if speed == 0

    wait(2) # the device's reset recovery
    tt_slot, tt_port = translator_for(port, speed)
    Usb.attach(device.controller, device.root_port, route, device.depth + 1, speed, tt_slot, tt_port)
  end

  # the device's speed after a reset, 0 if the port did not come up
  def reset_port(port)
    device.control_done?(TO_PORT, SET_FEATURE, PORT_RESET, port, 0)
    deadline = HW.hw_ticks + 50
    status = port_status(port)
    status = port_status(port) while status & RESET_CHANGED == 0 && HW.hw_ticks < deadline
    clear_changes(port)
    return 0 if status & ENABLED == 0

    if status & LOW_SPEED_DEVICE != 0 then UsbDevice::LOW_SPEED
    elsif status & HIGH_SPEED_DEVICE != 0 then UsbDevice::HIGH_SPEED
    else UsbDevice::FULL_SPEED
    end
  end

  # A low- or full-speed device behind a high-speed hub is reached through
  # that hub's transaction translator; behind a full-speed hub, through
  # whichever one that hub is reached through.
  def translator_for(port, speed)
    slow = [UsbDevice::LOW_SPEED, UsbDevice::FULL_SPEED].include?(speed)
    return [device.slot, port] if device.speed == UsbDevice::HIGH_SPEED && slow
    return [0, 0] if device.speed == UsbDevice::HIGH_SPEED

    [device.tt_slot, device.tt_port]
  end
end
