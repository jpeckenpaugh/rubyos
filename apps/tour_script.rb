# What the tour shows, step by step. Each step says what is on the screen
# (tour.say), does something a visitor could do, and waits so it can be read.
# The words it is written with are in apps/tour.rb.
module TourScript
  STEPS = 5

  # typed into Code and run there; the brackets and quotes that Code closes
  # by itself are typed all the same, as a person does
  PROGRAM = <<~'RUBY'.freeze
    # Typed by the tour. F5 runs it with Fluxpinel, the interpreter.
    %w[Spinel Fluxpinel RubyOS].each { |name| puts "Hello from #{name}!" }
    puts "#{RubyOS.wm.windows.size} windows are open."
  RUBY
  TASKS_LINE = "RubyOS.sched.tasks.map { |task| task.name }\n".freeze
  NOTIFY_LINE = "notify \"Hello from a line typed at the prompt\"\n".freeze

  def self.play(tour)
    tour.clear_desktop
    demo(tour)
    music(tour)
    code(tour)
    prompt(tour)
    farewell(tour)
  end

  def self.heading(step, text) = "#{step} of #{STEPS}   •   #{text}"

  def self.demo(tour)
    tour.say(heading(1, 'Every pixel is Ruby'),
             'RubyOS is an operating system written in Ruby. Spinel, matz’s compiler, turned it into ' \
             'machine code ahead of time. This plasma is a Ruby while loop over the pixels of a window.')
    demo = TourDemo.new
    tour.show(demo, 430, 120, 480, 270)
    tour.wait(9)
    tour.close(demo)
  end

  def self.music(tour)
    card = SoundCard.shared.present? ? 'the sound card' : 'a sound card (this machine has none, so it stays silent)'
    tour.say(heading(2, 'Every sample is Ruby'),
             "A synthesizer in Ruby plays the tune, and a driver in Ruby hands it to #{card}. " \
             'It runs as a task of the scheduler, so it keeps playing during the rest of the tour.')
    music = Music.new
    tour.show(music, 474, 40, 790, 452)
    tour.press(music, 'space')
    tour.wait(7)
  end

  def self.code(tour)
    tour.say(heading(3, 'Ruby you write runs at once'),
             'Code is an editor, compiled like everything else. What you type in it is run by Fluxpinel, ' \
             'an interpreter in the same image that shares the kernel’s objects. F5 runs the file.')
    code = Code.new
    code.load_text('tour.rb', '')
    tour.show(code, 340, 8, 680, 520)
    tour.type(code, PROGRAM)
    tour.wait(1)
    tour.press(code, 'f5')
    tour.wait(6)
  end

  def self.prompt(tour)
    tour.say(heading(4, 'A prompt on the running kernel'),
             'irb in the Terminal works on the live system. The first line asks the compiled scheduler ' \
             'for its tasks, this tour among them; the second has the window manager show a note.')
    terminal = Terminal.new
    tour.show(terminal, 664, 250, 600, 280)
    tour.type(terminal, "irb\n")
    tour.wait(1)
    tour.type(terminal, TASKS_LINE)
    tour.wait(3)
    tour.type(terminal, NOTIFY_LINE)
    tour.wait(5)
  end

  def self.farewell(tour)
    tour.say(heading(5, 'It is yours now'),
             'Click Music and press Space to pause the tune. Try Paint, Gem Miner, Weather or help in the Terminal. ' \
             'Welcome, in the start menu, starts this tour again.')
    tour.wait(9)
  end
end
