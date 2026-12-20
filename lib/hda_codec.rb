# One codec on an HD Audio link: the chip that turns the stream into sound.
#
# A codec is a graph of nodes ("widgets"). Its audio function group holds
# converters (a DAC turns a stream into an analog signal), mixers and
# selectors in between, and pins, the jacks and the built-in speakers. Every
# vendor wires the graph differently (Realtek, Conexant, IDT, QEMU's own), so
# the driver asks the codec: from each output pin it walks the connection
# lists back to a DAC, then switches the path on: power, connection choices,
# amplifiers unmuted, the pin's output and its external amplifier (EAPD,
# which laptop speakers need) on. All DACs found take the same stream, so
# speakers, headphones and line out play together.
class HDACodec
  # 12-bit verbs, each with 8 bits of payload
  GET_PARAMETER = 0xF00
  SET_CONNECTION_SELECT = 0x701
  GET_CONNECTION_LIST = 0xF02
  GET_POWER_STATE = 0xF05
  SET_POWER_STATE = 0x705
  SET_CONVERTER_STREAM = 0x706
  SET_PIN_CONTROL = 0x707
  SET_EAPD = 0x70C
  GET_CONFIGURATION = 0xF1C
  # 4-bit verbs, each with 16 bits of payload
  SET_CONVERTER_FORMAT = 0x2
  SET_AMPLIFIER = 0x3

  # parameters (GET_PARAMETER)
  VENDOR_ID = 0x00
  NODE_COUNT = 0x04 # the first node below this one, and how many
  FUNCTION_TYPE = 0x05
  WIDGET_CAPABILITIES = 0x09
  PCM_RATES = 0x0A
  PIN_CAPABILITIES = 0x0C
  INPUT_AMPLIFIER = 0x0D
  CONNECTION_LIST_LENGTH = 0x0E
  OUTPUT_AMPLIFIER = 0x12

  AUDIO_FUNCTION_GROUP = 0x01

  # widget types, in bits 20-23 of the widget capabilities
  CONVERTER_OUT = 0x0
  MIXER = 0x2
  SELECTOR = 0x3
  PIN = 0x4
  # widget capabilities
  HAS_INPUT_AMPLIFIER = 1 << 1
  HAS_OUTPUT_AMPLIFIER = 1 << 2
  OWN_AMPLIFIER_PARAMETERS = 1 << 3
  HAS_CONNECTION_LIST = 1 << 8
  DIGITAL = 1 << 9
  HAS_POWER_CONTROL = 1 << 10
  # pin capabilities
  HEADPHONE_DRIVE = 1 << 3
  OUTPUT_CAPABLE = 1 << 4
  EAPD_CAPABLE = 1 << 16
  # rates (PCM_RATES)
  RATE_44100 = 1 << 5
  RATE_48000 = 1 << 6

  # in a pin's configuration, which the firmware fills in: is anything
  # attached (bits 30-31), and what (bits 20-23)
  NOTHING_ATTACHED = 1
  LINE_OUT = 0x0
  SPEAKER = 0x1
  HEADPHONE = 0x2

  PIN_OUTPUT = 0x40
  PIN_HEADPHONE_AMPLIFIER = 0x80
  EAPD_ON = 0x02
  POWER_ON = 0 # state D0

  # the amplifier payload: which amplifiers, which input, mute and gain
  AMPLIFIER_OUTPUT = 1 << 15
  AMPLIFIER_INPUT = 1 << 14
  AMPLIFIER_BOTH_SIDES = (1 << 13) | (1 << 12)
  AMPLIFIER_MUTE = 1 << 7

  LONGEST_PATH = 5 # nodes from pin to DAC, as Linux allows
  MOST_CONNECTIONS = 32
  POWER_TICKS = 10

  attr_reader :address, :vendor_id

  def initialize(link, address)
    @link = link
    @address = address
    @vendor_id = parameter(0, VENDOR_ID)
    @function_group = 0
    @first_node = 0
    @capabilities = [] # of the nodes from @first_node on
    @paths = [] # each from a pin to a DAC, pin first
    @volume_nodes = []
    @volume_gains = [] # each volume node's gain for 0 dB
    find_function_group
    load_capabilities
  end

  # true when an output pin leads to a DAC
  def finds_outputs?
    @paths = paths_from(output_pins(true))
    @paths = paths_from(output_pins(false)) if @paths.empty? # the firmware left the pins undescribed
    !@paths.empty?
  end

  # true unless a DAC on the paths lacks 48 kHz and offers 44.1 kHz
  def plays_48000?
    @paths.all? do |path|
      rates = converter_rates(path.last)
      rates == 0 || (rates & RATE_48000) != 0 || (rates & RATE_44100) == 0
    end
  end

  # Switches the paths on, their DACs listening to the stream with this tag
  # and in this format (the controller's stream format register).
  def connect(stream_tag, format)
    power_up(@function_group)
    wait_until_powered
    @paths.each { |path| connect_path(path, stream_tag, format) }
  end

  # Sets the volume amplifiers of the paths, 0 muting them.
  def apply_volume(percent)
    index = 0
    while index < @volume_nodes.size
      gain = percent == 0 ? AMPLIFIER_MUTE : @volume_gains[index] * percent / 100
      set_amplifier(@volume_nodes[index], AMPLIFIER_OUTPUT | AMPLIFIER_BOTH_SIDES | gain)
      index += 1
    end
  end

  # false when the paths have no amplifier with steps below 0 dB: then the
  # volume has to be applied to the samples
  def volume_control? = !@volume_nodes.empty?

  # for the serial log: "pin 0x14 > 0x0c > 0x02, pin 0x21 > ..."
  def path_summary
    @paths.map { |path| "pin #{path.map { |node| format('0x%02x', node) }.join(' > ')}" }.join(', ')
  end

  private

  def parameter(node, which) = @link.command(@address, node, (GET_PARAMETER << 8) | which)
  def control(node, verb, payload) = @link.command(@address, node, (verb << 8) | (payload & 0xFF))
  def set_amplifier(node, payload) = @link.command(@address, node, (SET_AMPLIFIER << 16) | payload)

  # the codec's audio function group (a modem codec has none)
  def find_function_group
    node, count = node_range(0)
    last = node + count
    node += 1 while node < last && (parameter(node, FUNCTION_TYPE) & 0xFF) != AUDIO_FUNCTION_GROUP
    @function_group = node if node < last
  end

  def node_range(node)
    range = parameter(node, NODE_COUNT)
    [(range >> 16) & 0xFF, range & 0xFF]
  end

  def load_capabilities
    return if @function_group == 0

    @first_node, count = node_range(@function_group)
    count.times { |offset| @capabilities << parameter(@first_node + offset, WIDGET_CAPABILITIES) }
  end

  def capabilities(node)
    index = node - @first_node
    index >= 0 && index < @capabilities.size ? @capabilities[index] : 0
  end

  def widget_type(node) = (capabilities(node) >> 20) & 0xF
  def digital?(node) = (capabilities(node) & DIGITAL) != 0

  # Analog pins that can drive a signal out. Trusting the configuration,
  # only those the firmware marks as line out, speaker or headphone.
  def output_pins(trust_configuration)
    pins = []
    @capabilities.size.times do |offset|
      node = @first_node + offset
      next unless widget_type(node) == PIN && !digital?(node)
      next if (parameter(node, PIN_CAPABILITIES) & OUTPUT_CAPABLE) == 0
      next if trust_configuration && !output_device?(node)

      pins << node
    end
    pins
  end

  def output_device?(node)
    configuration = control(node, GET_CONFIGURATION, 0)
    device = (configuration >> 20) & 0xF
    (configuration >> 30) != NOTHING_ATTACHED && [LINE_OUT, SPEAKER, HEADPHONE].include?(device)
  end

  def paths_from(pins)
    paths = []
    pins.each do |pin|
      path = path_to_converter(pin, 1)
      paths << path unless path.empty?
    end
    paths
  end

  # the nodes from node to an analog DAC, node first; [] when none is
  # within LONGEST_PATH
  def path_to_converter(node, length)
    type = widget_type(node)
    return [node] if type == CONVERTER_OUT && !digital?(node)
    return [] if length >= LONGEST_PATH || ![PIN, MIXER, SELECTOR].include?(type)

    connections(node).each do |source|
      rest = path_to_converter(source, length + 1)
      return [node] + rest unless rest.empty?
    end
    []
  end

  # The nodes a node takes its signal from. The list comes four entries at a
  # time (two in the long form); an entry with the range bit stands for
  # every node from the one before it up to itself.
  def connections(node)
    sources = []
    return sources if (capabilities(node) & HAS_CONNECTION_LIST) == 0

    length = parameter(node, CONNECTION_LIST_LENGTH)
    long_form = (length & 0x80) != 0
    count = [length & 0x7F, MOST_CONNECTIONS].min
    per_answer = long_form ? 2 : 4
    bits = long_form ? 16 : 8
    index = 0
    answer = 0
    while index < count
      answer = control(node, GET_CONNECTION_LIST, index) if index % per_answer == 0
      add_connection(sources, (answer >> (bits * (index % per_answer))) & ((1 << bits) - 1), bits)
      index += 1
    end
    sources
  end

  def add_connection(sources, entry, bits)
    range = (entry >> (bits - 1)) & 1
    source = entry & ((1 << (bits - 1)) - 1)
    previous = sources.empty? ? source : sources.last
    if range == 1 && source > previous
      ((previous + 1)..source).each { |node| sources << node if sources.size < MOST_CONNECTIONS }
    else
      sources << source
    end
  end

  # the DAC's rates, or the function group's when it has none of its own
  def converter_rates(converter)
    rates = parameter(converter, PCM_RATES)
    rates == 0 ? parameter(@function_group, PCM_RATES) : rates
  end

  def power_up(node) = control(node, SET_POWER_STATE, POWER_ON)

  # The state reached is in bits 4-7 of the power state.
  def wait_until_powered
    deadline = HW.hw_ticks + POWER_TICKS
    polls = 0
    while ((control(@function_group, GET_POWER_STATE, 0) >> 4) & 0xF) != POWER_ON
      return if HW.hw_ticks >= deadline || polls >= 1000 || @link.dead?

      polls += 1
    end
  end

  def connect_path(path, stream_tag, format)
    path.each { |node| power_up(node) if (capabilities(node) & HAS_POWER_CONTROL) != 0 }
    (path.size - 1).times { |index| connect_to_source(path[index], path[index + 1]) }
    path.each { |node| unmute_output(node) }
    switch_on_pin(path.first)
    start_converter(path.last, stream_tag, format)
    remember_volume_node(path)
  end

  # Chooses the source on a selector or pin; a mixer adds all its inputs,
  # so there the source's input amplifier is unmuted instead.
  def connect_to_source(node, source)
    index = connection_index(node, source)
    control(node, SET_CONNECTION_SELECT, index) if widget_type(node) != MIXER
    return if (capabilities(node) & HAS_INPUT_AMPLIFIER) == 0

    gain = zero_db_gain(amplifier_capabilities(node, INPUT_AMPLIFIER))
    set_amplifier(node, AMPLIFIER_INPUT | AMPLIFIER_BOTH_SIDES | (index << 8) | gain)
  end

  # where source is in node's connection list: the number the verbs take
  def connection_index(node, source)
    sources = connections(node)
    index = 0
    index += 1 while index < sources.size && sources[index] != source
    index < sources.size ? index : 0
  end

  def unmute_output(node)
    return if (capabilities(node) & HAS_OUTPUT_AMPLIFIER) == 0

    gain = zero_db_gain(amplifier_capabilities(node, OUTPUT_AMPLIFIER))
    set_amplifier(node, AMPLIFIER_OUTPUT | AMPLIFIER_BOTH_SIDES | gain)
  end

  def switch_on_pin(pin)
    capabilities = parameter(pin, PIN_CAPABILITIES)
    headphone = (capabilities & HEADPHONE_DRIVE) != 0 && ((control(pin, GET_CONFIGURATION, 0) >> 20) & 0xF) == HEADPHONE
    control(pin, SET_PIN_CONTROL, PIN_OUTPUT | (headphone ? PIN_HEADPHONE_AMPLIFIER : 0))
    control(pin, SET_EAPD, EAPD_ON) if (capabilities & EAPD_CAPABLE) != 0
  end

  # the format first: some DACs take the stream only with a format
  def start_converter(converter, stream_tag, format)
    @link.command(@address, converter, (SET_CONVERTER_FORMAT << 16) | format)
    control(converter, SET_CONVERTER_STREAM, stream_tag << 4) # channel 0 and 1
  end

  # The volume goes to the output amplifier with steps nearest the DAC:
  # usually the DAC's own.
  def remember_volume_node(path)
    index = path.size - 1
    index -= 1 while index >= 0 && zero_db_gain(output_amplifier(path[index])) == 0
    return if index < 0 || @volume_nodes.include?(path[index])

    node = path[index]
    @volume_nodes << node
    @volume_gains << zero_db_gain(output_amplifier(node))
  end

  # the output amplifier's description; 0 without one, which has no steps
  def output_amplifier(node)
    return 0 if (capabilities(node) & HAS_OUTPUT_AMPLIFIER) == 0

    amplifier_capabilities(node, OUTPUT_AMPLIFIER)
  end

  # A widget may have its own amplifier description or share the
  # function group's.
  def amplifier_capabilities(node, which)
    parameter((capabilities(node) & OWN_AMPLIFIER_PARAMETERS) == 0 ? @function_group : node, which)
  end

  def steps(amplifier) = (amplifier >> 8) & 0x7F

  # The offset is the step that plays at 0 dB: louder steps above it could clip.
  def zero_db_gain(amplifier)
    offset = amplifier & 0x7F
    steps = steps(amplifier)
    offset > steps ? steps : offset
  end
end
