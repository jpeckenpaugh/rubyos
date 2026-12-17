# Terminal: the shell, and irb on the running kernel (Fluxpinel)
class Terminal < App
  # Interpreted: irb's helpers. A task is a Fiber, as in the kernel.
  IRB_PRELUDE = <<~'RUBY'.freeze
    def wm = RubyOS.wm
    def files = RubyOS.files
    def ps = RubyOS.sched.tasks.each { |t| puts "#{t.pid}  #{t.name}  #{t.runs} runs" }.size
    def kill(pid) = (RubyOS.sched.kill(pid); nil)
    def open_app(name) = (RubyOS.launch(name); nil)
    def notify(text) = (RubyOS.wm.notify(text); nil)
    def fetch(url) = RubyOS.net.fetch(url)

    def spawn(name = "irb task", &block)
      RubyOS.sched.adopt(name, Fiber.new do
        block.call
      rescue Exception => e
        puts "[#{name}] #{e.class}: #{e.message}"
      end)
    end

    # let the other tasks run for a while (inside spawn)
    def pause(seconds)
      till = Port.ticks + (seconds * 100).to_i
      Fiber.yield while Port.ticks < till
    end
  RUBY

  def title = @irb ? 'Terminal — irb' : 'Terminal'
  def icon_glyph = '>_'
  def icon_color = 0xFF2E3440
  def initial_size = [720, 440]

  # each command: what follows it, and what it does (help prints these)
  HELP = {
    'help' => ['', 'this list'],
    'irb' => ['', 'a live Ruby prompt on the running kernel (exit leaves)'],
    'run' => ['FILE', 'run a Ruby file and show what it prints and its value'],
    'edit' => ['FILE', 'open a file in Code'],
    'install' => ['FILE', 'put a live app (a file with class X < App) into the start menu'],
    'uninstall' => ['FILE', 'take a live app out of the start menu'],
    'examples' => ['', 'write the example live apps and sketches again'],
    'open' => ['APP', 'start an app: open Clock'],
    'ls' => ['', 'the files and their sizes'],
    'cat' => ['FILE', 'print a file'],
    'write' => ['FILE TEXT', 'make a file with this text'],
    'cp' => ['FROM TO', 'copy a file'],
    'mv' => ['FROM TO', 'rename a file'],
    'rm' => ['FILE', 'delete a file'],
    'grep' => ['PATTERN', 'the lines of all files that match a regular expression'],
    'echo' => ['TEXT', 'print the text'],
    'ps' => ['', 'the tasks of the scheduler'],
    'kill' => ['PID', 'end a task'],
    'spawn' => ['', 'start a task that looks for the 2000th prime'],
    'mem' => ['', 'memory in use, page faults, garbage collections'],
    'lspci' => ['', 'the PCI devices'],
    'date' => ['', 'the date and time of the hardware clock'],
    'ifconfig' => ['', 'the network card and its addresses'],
    'ping' => ['HOST', 'ask a host four times whether it is there (Ctrl+C stops)'],
    'host' => ['NAME', 'look up the address of a name'],
    'curl' => ['URL', 'fetch a web address over HTTP and print it'],
    'weather' => ['PLACE', 'the weather there, from wttr.in'],
    'ntp' => ['', 'ask a time server for the time'],
    'tcpdump' => ['[FILTER]', 'print every network frame as it passes: tcpdump dns (again, or Ctrl+C, stops)'],
    'history' => ['', 'the commands typed so far'],
    'fib' => ['N', 'the Nth Fibonacci number, slowly (a benchmark)'],
    'churn' => ['', 'allocate 800 MB to exercise the garbage collector'],
    'raise' => ['', 'raise an exception in ring 0 and survive it'],
    'clear' => ['', 'empty the screen (also Ctrl+L)'],
    'reboot' => ['', 'restart the machine']
  }.freeze
  COMMANDS = HELP.keys.freeze
  # what Tab completes at the irb prompt
  IRB_WORDS = %w[files wm ps kill open_app notify spawn pause fetch exit puts RubyOS Port Clock PCI Fiber].freeze
  FILE_COMMANDS = %w[run edit cat cp mv rm write install uninstall].freeze

  CELL_H = 18
  PAD_X = 12
  PAD_Y = 8
  BACKGROUND = 0xFF101118
  LINE_LIMIT = 1000
  BLINK_TICKS = 53 # half a blink, in 10 ms ticks
  INPUT_LIMIT = 400

  def initialize
    super
    @char_w = UI.mono_w
    @lines = []
    @colors = []
    @input = TextField.new('', INPUT_LIMIT)
    @shell_history = CommandHistory.new
    @irb_history = CommandHistory.new
    @irb = false
    @session = nil
    @prompt = 'ruby> '
    @scroll = 0 # rows scrolled back from the newest
    @blink_start = 0
    @blink_on = true
    @focused = false
    @full_redraw = true
    @open = false
    @operation = nil # the network operation whose messages are printed as they come
    @request = nil # the same, when it is an HTTP request whose answer is printed at the end
    @weather = false # that request asks wttr.in
    @printed_messages = 0
    @program = nil # the Ruby that runs for this window (run FILE, an irb line), a task of its own
    @irb_line = nil # the same, when it is an irb line
    @program_file = ''
    @typed_ahead = [] # lines entered while the program ran; they run after it
    @dump_filter = nil # tcpdump is running: the frames it prints
    @dump_from = 0 # the number of the last frame it has seen
    @dumped = 0
    puts_line(RubyOS.files.read('motd'), Theme::DIM) if RubyOS.files.exist?('motd')
    puts_line('Type help, or irb for a live Ruby prompt. Tab completes, ↑ recalls.', Theme::DIM)
  end

  def history = @irb ? @irb_history : @shell_history
  def columns = [(width - (2 * PAD_X)) / @char_w, 10].max
  def rows = [(height - (2 * PAD_Y)) / CELL_H, 1].max
  def max_scroll = [@lines.size + 1 - rows, 0].max

  # ---- the lines on the screen ----

  def puts_line(text, color = Theme::TEXT)
    @open = false
    text.split("\n", -1).each { |line| add_wrapped(line, color) }
    trim_lines
    @scroll = 0
    changed
  end

  # a line longer than the window continues on the next row
  def add_wrapped(line, color)
    rest = line.gsub("\t", '  ')
    wide = columns
    while rest.length > wide
      @lines << rest[0, wide]
      @colors << color
      rest = rest[wide, rest.length - wide]
    end
    @lines << rest
    @colors << color
  end

  def trim_lines
    while @lines.size > LINE_LIMIT
      @lines.shift
      @colors.shift
    end
  end

  # what puts printed (Kernel#puts goes to the stdout queue); a line
  # without its newline stays open for the next write
  def write(text)
    if @open && !@lines.empty?
      @colors.pop
      text = @lines.pop + text
    end
    text.split("\n", -1).each { |line| add_wrapped(line, Theme::TEXT) }
    @open = !text.end_with?("\n")
    unless @open
      @lines.pop
      @colors.pop
    end
    trim_lines
    @scroll = 0
    changed
  end

  def clear
    @lines = []
    @colors = []
    @scroll = 0
  end

  # ---- drawing ----

  def changed
    @full_redraw = true
    invalidate
  end

  def resized(_width, _height)
    @scroll = @scroll.clamp(0, max_scroll)
    changed
  end

  # the first of the rows shown; the row after the last line is the prompt
  def first_row = [@lines.size + 1 - rows - @scroll, 0].max
  def row_y(row) = PAD_Y + ((row - first_row) * CELL_H)
  def prompt_shown? = first_row + rows > @lines.size

  # A blink draws only the prompt's row; everything else draws all.
  def draw(canvas)
    if @full_redraw
      @full_redraw = false
      canvas.clear(BACKGROUND)
      draw_lines(canvas)
      UI.scrollbar(canvas, 0, 0, width, height, first_row, rows, @lines.size + 1)
    end
    draw_prompt(canvas) if prompt_shown?
  end

  def draw_lines(canvas)
    row = first_row
    last = [first_row + rows, @lines.size].min
    while row < last
      canvas.text(PAD_X, row_y(row), @lines[row], @colors[row], Gfx::MONO)
      row += 1
    end
  end

  # the prompt and the line being typed; a line wider than the window
  # shows the part around the cursor
  def draw_prompt(canvas)
    y = row_y(@lines.size)
    canvas.fill(0, y, width - 10, CELL_H, BACKGROUND)
    prompt = running? ? '' : @prompt # no prompt while a program runs: what is typed waits for it
    typed = prompt + @input.text
    cursor = prompt.length + @input.cursor
    hidden = [cursor - columns + 1, 0].max
    shown_prompt = hidden < prompt.length ? prompt[hidden, prompt.length - hidden] : ''
    x = canvas.text(PAD_X, y, shown_prompt, Theme::ACCENT, Gfx::MONO)
    from = [hidden, prompt.length].max
    canvas.text(x, y, typed[from, columns - shown_prompt.length].to_s, Theme::TEXT, Gfx::MONO)
    draw_cursor(canvas, PAD_X + ((cursor - hidden) * @char_w), y)
  end

  # a block while the window has the keyboard, an outline otherwise
  def draw_cursor(canvas, x, y)
    if @focused
      canvas.fill(x, y + 2, 2, CELL_H - 3, @blink_on ? 0xFFE8E9F0 : 0x30E8E9F0)
    else
      canvas.rrect_line(x, y + 2, @char_w, CELL_H - 3, 1, Theme::FAINT)
    end
  end

  def blink
    focused = RubyOS.wm.focused == window
    blink_on = ((Port.ticks - @blink_start) / BLINK_TICKS).even?
    return if focused == @focused && (blink_on == @blink_on || !focused)

    @focused = focused
    @blink_on = blink_on
    invalidate
  end

  def tick
    follow_operation if following?
    follow_program if running?
    dump_frames if dumping?
    blink
  end

  # ---- the mouse and the keyboard ----

  def mouse(event)
    scroll_by(-event.wheel * 3) if event.kind == 'wheel'
  end

  def scroll_by(count)
    @scroll = (@scroll + count).clamp(0, max_scroll)
    changed
  end

  def key(event)
    @blink_start = Port.ticks
    @blink_on = true
    return scroll_by(rows - 1) if event.name == 'pgup'
    return scroll_by(1 - rows) if event.name == 'pgdn'

    @scroll = 0
    if event.ctrl
      control_key(event.name)
    else
      plain_key(event)
    end
    changed
  end

  def plain_key(event)
    case event.name
    when 'enter' then submit
    when 'up' then @input.text = history.older(@input.text)
    when 'down' then @input.text = history.newer(@input.text)
    when 'tab' then complete
    when 'esc' then @input.clear
    else @input.key(event)
    end
  end

  def control_key(name)
    case name
    when 'c' then interrupt
    when 'l' then clear
    when 'u' then @input.clear
    when 'v' then @input.insert(Clipboard.text.split("\n")[0].to_s)
    end
  end

  # Ctrl+C stops what runs: the program, or else the network command, or else tcpdump
  def interrupt
    program = @program
    if program
      @typed_ahead.clear
      program.stop
    elsif following?
      stop_following
    elsif dumping?
      stop_dump
    else
      cancel_line
    end
  end

  # Ctrl+C: the line typed so far is dropped
  def cancel_line
    puts_line("#{@prompt}#{@input.text}^C", Theme::DIM)
    @input.clear
  end

  # Enter. While a program runs the line waits for its end, as in any terminal.
  def submit
    line = @input.text.dup
    @input.clear
    if running?
      @typed_ahead << line
    else
      enter(line)
    end
  end

  def enter(line)
    history.add(line)
    puts_line(@prompt + line, Theme::DIM)
    Serial.log "shell: #{line}"
    RubyOS.stdout_sink = self
    @irb ? feed_irb(line) : run(line)
  end

  def closed
    RubyOS.stdout_sink = nil if RubyOS.stdout_sink == self
    @typed_ahead.clear
    @program&.stop
    stop_dump if dumping?
  end

  # ---- Tab: the word before the cursor is completed ----

  def complete
    before = @input.text[0, @input.cursor]
    space = before.rindex(' ')
    word = space ? before[space + 1, before.length - space - 1] : before
    matches = Completion.matches(completion_words(before, word), word)
    return if matches.empty?

    ending = Completion.common_prefix(matches)
    ending += ' ' if matches.size == 1 && !@irb
    @input.insert(ending[word.length, ending.length - word.length].to_s)
    puts_line(matches.join('  '), Theme::DIM) if matches.size > 1 && ending == word
  end

  # the first word is a command; after it come file names, or app names for open
  def completion_words(before, word)
    return IRB_WORDS + RubyOS.files.names if @irb
    return COMMANDS if before.length == word.length

    command = before.split[0].to_s
    return RubyOS.all_app_names if command == 'open'

    FILE_COMMANDS.include?(command) ? RubyOS.files.names : []
  end

  def start_irb
    unless @session
      Fluxpinel.eval(IRB_PRELUDE)
      @session = Fluxpinel.session
    end
    @irb = true
    @prompt = 'fx> '
    retitle
    puts_line('Fluxpinel. Try: files, wm.notify("hi"), ps, spawn, open_app("Terminal"), Port. exit leaves.', Theme::DIM)
  end

  # ---- programs: a file or an irb line runs as a task, and the window goes on ----

  def running? = !@program.nil?

  def feed_irb(line)
    irb_line = IrbLine.new(@session, line, self).start
    @irb_line = irb_line
    @program = irb_line
  end

  # every frame while a program runs: its end is printed, then what was typed meanwhile runs
  def follow_program
    program = @program
    return if program.nil? || !program.done?

    irb_line = @irb_line
    @program = nil
    @irb_line = nil
    if irb_line
      show_reply(irb_line)
    else
      show_outcome(program)
    end
    enter(@typed_ahead.shift) until running? || @typed_ahead.empty?
    changed
  end

  def show_reply(irb_line)
    return restart_session if irb_line.state == Program::KILLED
    return leave_irb if irb_line.session_closed

    reply = irb_line.reply
    at = reply.rindex("\n")
    puts_line(reply_text(reply[0, at]), reply_color(reply)) if at && at > 0
    @prompt = "#{at ? reply[at + 1, reply.size] : reply} "
    @prompt = @prompt.sub('  ', ' ')
  end

  # The line's task was ended (kill, System Monitor) in the middle of the
  # line, and the session with it: a new one takes its place.
  def restart_session
    @session = Fluxpinel.session
    @prompt = 'fx> '
    puts_line('The line was killed. This is a new session: its local variables are gone.', Theme::YELLOW)
  end

  def leave_irb
    @irb = false
    @session = nil
    @prompt = 'ruby> '
    retitle
  end

  # an error reads "message (Class)"; Ctrl+C reads as in irb
  def reply_text(text) = Fluxpinel.stopped?(text) ? "^C  Interrupt: #{Fluxpinel::STOPPED}" : text

  def reply_color(reply)
    reply.include?('Error') || Fluxpinel.stopped?(reply) ? Theme::YELLOW : Theme::GREEN
  end

  def run(line)
    command, *args = line.split
    return if command.nil?

    ran_system?(command, args) || ran_files?(command, args) || ran_network?(command, args) ||
      ran_capture?(command, args) || ran_demo?(command, args) || ran_live?(command, args) ||
      puts_line("#{command}: command not found", Theme::YELLOW)
  rescue StandardError => e
    RubyOS.wm.drain_stdout
    puts_line("#{e.class}: #{e.message}", Theme::YELLOW)
  end

  # each ran_*? runs the command and returns true when it knew the command
  def ran_system?(command, args)
    case command
    when 'help' then show_help
    when 'irb' then start_irb
    when 'open' then RubyOS.launch(args.join(' '))
    when 'ps' then RubyOS.sched.tasks.each { |t| puts_line(format('%3d  %-14s %7d runs', t.pid, t.name, t.runs)) }
    when 'kill' then RubyOS.sched.kill(args[0].to_i)
    when 'mem' then show_memory
    when 'lspci' then PCI.scan.each { |device| puts_line(device) }
    when 'date' then puts_line(Clock.now)
    when 'history' then history.entries.each_with_index { |line, index| puts_line(format('%4d  %s', index + 1, line)) }
    when 'echo' then puts_line(args.join(' '))
    when 'clear' then clear
    when 'reboot' then RubyOS.reboot
    else return false
    end
    true
  end

  def show_help
    HELP.each { |name, about| puts_line(format('  %-16s %s', "#{name} #{about[0]}", about[1])) }
    puts_line('Tab completes commands and file names, ↑ ↓ recall, PgUp PgDn scroll back.', Theme::DIM)
  end

  def ran_files?(command, args)
    files = RubyOS.files
    case command
    when 'ls' then files.names.each { |name| puts_line(format('%7d  %s', files.read(name).bytesize, name)) }
    when 'cat' then puts_line(file_text(args[0]))
    when 'write' then files[file_argument(args[0])] = args.drop(1).join(' ')
    when 'cp' then files[file_argument(args[1])] = file_text(args[0]).dup
    when 'mv' then move_file(args[0], args[1])
    when 'rm' then files.delete(args[0]) if file_text(args[0])
    when 'grep' then grep(Regexp.new(args[0].to_s))
    when 'run' then run_file(args[0])
    when 'edit' then RubyOS.open_file('Code', args[0]) if file_text(args[0])
    else return false
    end
    true
  end

  # the text of the file a command names; a missing name or file is an error with a plain message
  def file_text(name)
    RubyOS.files[file_argument(name)] || raise(ArgumentError, "no file called #{name}")
  end

  def file_argument(name)
    raise ArgumentError, 'which file? (ls lists them)' if name.nil? || name.empty?

    name
  end

  def move_file(from, to)
    text = file_text(from)
    RubyOS.files[file_argument(to)] = text
    RubyOS.files.delete(from) unless from == to
  end

  # runs a Ruby file in the interpreter, as F5 in Code does
  def run_file(name)
    source = file_text(name)
    return open_live(name, source) if LiveCode.live?(source)

    @program_file = name
    @program = Program.new("run #{name}", source, self).start
  end

  def show_outcome(program)
    case program.state
    when Program::FINISHED
      puts_line("=> #{program.value}", Theme::GREEN)
      puts_line("ran #{@program_file} in #{program.ticks * 10} ms", Theme::DIM)
    when Program::STOPPED then puts_line("^C  Interrupt: #{program.error_message}", Theme::YELLOW)
    when Program::KILLED then puts_line("#{@program_file}: killed", Theme::YELLOW)
    else puts_line("#{program.error_class}: #{program.error_message}", Theme::YELLOW)
    end
  end

  def ran_demo?(command, args)
    case command
    when 'spawn' then spawn_primes
    when 'fib' then puts_line(fib(args[0].to_i).to_s)
    when 'churn' then churn
    when 'raise' then raise ArgumentError, 'raised in ring 0'
    else return false
    end
    true
  end

  def show_memory
    puts_line(format('%d MB RAM, %d KB in use, %d page faults, GC ran %d times',
                     HW.hw_stat(0) >> 20, HW.hw_stat(1) >> 10, HW.hw_stat(2), GC.count))
  end

  def grep(pattern)
    RubyOS.files.names.each do |name|
      RubyOS.files.read(name).each_line { |l| puts_line("#{name}: #{l.chomp}") if pattern.match?(l) }
    end
  end

  # allocates about 800 MB in small strings to exercise the garbage collector
  def churn
    total = 0
    400_000.times { |i| total += (('x' * 2000) + i.to_s).bytesize }
    puts_line("allocated #{total >> 20} MB")
  end

  def fib(n) = n < 2 ? n : fib(n - 1) + fib(n - 2)

  def spawn_primes
    term = self
    pid = RubyOS.sched.spawn('primes') do
      n = 2
      count = 0
      while count < 2000
        count += 1 if (2..Integer.sqrt(n)).none? { |d| n % d == 0 }
        n += 1
        Fiber.yield if n % 50 == 0
      end
      term.puts_line("[primes] the 2000th prime is #{n - 1}", Theme::GREEN)
    end
    puts_line("started pid #{pid}")
  end
end

# The lines typed at a prompt, for ↑ and ↓. The line being typed when the
# walk starts is kept and comes back below the newest entry.
class CommandHistory
  LIMIT = 200

  attr_reader :entries

  def initialize
    @entries = []
    @position = 0
    @draft = ''
  end

  def add(line)
    @entries << line unless line.strip.empty? || line == @entries[-1]
    @entries.shift while @entries.size > LIMIT
    @position = @entries.size
  end

  def older(current)
    return current if @position == 0

    @draft = current.dup if @position == @entries.size
    @position -= 1
    @entries[@position]
  end

  def newer(current)
    return current if @position >= @entries.size

    @position += 1
    @position == @entries.size ? @draft : @entries[@position]
  end
end

# Tab completion: the words that start with what was typed.
module Completion
  def self.matches(words, prefix) = words.select { |word| word.start_with?(prefix) }.sort

  # what all the words begin with
  def self.common_prefix(words)
    prefix = words[0].to_s
    words.each do |word|
      prefix = prefix[0, prefix.length - 1] until word.start_with?(prefix)
    end
    prefix
  end
end
