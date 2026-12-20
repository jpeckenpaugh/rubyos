# System Monitor: memory, CPU, the tasks with their share of the CPU, the
# PCI devices and the kernel's log.

# Microseconds since boot. The timer interrupt only counts 10 ms ticks; the
# PIT's own counter tells how far into the current tick we are.
module PreciseTime
  PIT_HZ = 1_193_182
  RELOAD = PIT_HZ / 100 # the divisor RubyOS.main programs: 100 interrupts a second
  READ_BACK_CHANNEL0 = 0xC2 # latch the count and the status of channel 0

  def self.micros
    return LocalApic.micros_since_boot if SystemTimer.local_apic? # the PIT may not even count then (lib/timer.rb)

    tick = -1
    into_tick = 0
    while tick != HW.hw_ticks # an interrupt in between: the count belongs to another tick, read again
      tick = HW.hw_ticks
      Port.outb(0x43, READ_BACK_CHANNEL0)
      status = Port.inb(0x40)
      count = Port.inb(0x40) | (Port.inb(0x40) << 8)
      into_tick = counts_into_tick(status, count)
    end
    (tick * 10_000) + (into_tick * 10_000 / RELOAD)
  end

  # Mode 3 (square wave) counts down by two, twice per period; the output
  # pin, bit 7 of the status, is high during the first half.
  def self.counts_into_tick(status, count)
    into_half = (RELOAD - count.clamp(0, RELOAD)) / 2
    (status & 0x80) == 0 ? (RELOAD / 2) + into_half : into_half
  end
end

class SystemMonitor < App
  HISTORY = 120 # samples in a graph: a minute at two a second
  SAMPLE_TICKS = 50 # Port.ticks between samples
  MARGIN = 16
  GAP = 12
  CARD_H = 84
  GRAPH_H = 150
  MIN_GRAPH_H = 96
  MIN_LIST_H = 160
  MIN_VISIBLE_LIST_H = 120 # the header, a row and the End task button
  CARD_LABELS = ['Memory', 'CPU busy', 'Uptime', 'Garbage collector'].freeze
  ROW_H = 24
  END_BUTTON_W = 96
  SIDE_TABS = ['PCI devices', 'Kernel log'].freeze
  DEVICES = 0
  KERNEL_LOG = 1
  SIDE_TAB_W = 104
  LOG_LINE_H = 17

  def title = 'System Monitor'
  def icon_glyph = '▲'
  def icon_color = 0xFF0EA5A4
  def initial_size = [760, 548]

  def initialize
    super
    @memory_history = []
    @busy_history = []
    @devices = []
    @tasks = []
    @busy_before = {} # pid → Task#busy_ticks at the last sample
    @cpu_shares = {}  # pid → percent of the time since then
    @sampled_at = Port.ticks
    @side_tab = DEVICES
    @hover_tab = -1
    @log_back = 0 # lines scrolled back from the newest
    @selected_pid = 0
    @hover_row = -1
    @hover_end = false
    @frames = 0
    @idle_micros = 0
    @probe_at = 0
    @last_tick_at = 0
    @window_started_at = 0
    @next_sample = 0
    @busy_percent = 0
    @fps = 0
    @probe_pid = 0
    @warming_up = true
    @sample_shown = false
    @backdrop = Canvas.new(1, 1)
    @backdrop_stale = true
  end

  # The probe is a task that runs once per scheduler round, after the desktop
  # frame and just before the CPU halts. From the probe to the next frame the
  # CPU is (almost all) halted: that time is idle.
  def start_probe
    monitor = self
    @probe_pid = RubyOS.sched.spawn('monitor probe') do
      loop do
        monitor.probe_ran
        Fiber.yield
      end
    end
    @devices = PCI.scan
    @backdrop_stale = true
    @last_tick_at = PreciseTime.micros
    @window_started_at = @last_tick_at
  end

  def probe_ran
    @probe_at = PreciseTime.micros
  end

  def closed
    RubyOS.sched.kill(@probe_pid) if @probe_pid > 0
  end

  def tick
    start_probe if @probe_pid == 0
    now = PreciseTime.micros
    @idle_micros += now - @probe_at if @probe_at > @last_tick_at && now > @probe_at
    @last_tick_at = now
    @frames += 1
    schedule_next_sample if @sample_shown
    return if Port.ticks < @next_sample

    take_sample(now)
    @sample_shown = true # in this frame
    invalidate
  end

  # The next sample waits half a second from the end of the frame that showed
  # the last one: a large window takes long to draw, and counting from its
  # start would redraw it every frame and leave no time for anything else.
  def schedule_next_sample
    @sample_shown = false
    @next_sample = Port.ticks + SAMPLE_TICKS
  end

  def take_sample(now)
    elapsed = [now - @window_started_at, 1].max
    busy_percent = (100 - (@idle_micros * 100 / elapsed)).clamp(0, 100)
    fps = @frames * 1_000_000 / elapsed
    @frames = 0
    @idle_micros = 0
    @window_started_at = now
    @tasks = RubyOS.sched.tasks.dup
    measure_cpu_shares
    record(busy_percent, fps) unless first_sample?
  end

  # Each task's share of the time since the last sample, from the timer
  # ticks the scheduler counted inside its steps. A tick is 10 ms: a task
  # that always runs shorter than that shows less than it uses.
  def measure_cpu_shares
    now = Port.ticks
    elapsed = [now - @sampled_at, 1].max
    @sampled_at = now
    busy_now = {}
    @cpu_shares = {}
    @tasks.each do |task|
      busy_now[task.pid] = task.busy_ticks
      @cpu_shares[task.pid] = ((task.busy_ticks - @busy_before.fetch(task.pid, task.busy_ticks)) * 100 / elapsed)
                              .clamp(0, 100)
    end
    @busy_before = busy_now
  end

  # The first window began before the probe had run, so it holds no idle
  # time and would read 100% busy.
  def first_sample?
    return false unless @warming_up

    @warming_up = false
    true
  end

  def record(busy_percent, fps)
    @busy_percent = busy_percent
    @fps = fps
    remember(@busy_history, busy_percent)
    remember(@memory_history, memory_used * 100 / [memory_total, 1].max)
  end

  def remember(history, value)
    history << value
    history.shift while history.size > HISTORY
  end

  def memory_total = HW.hw_stat(0)
  def memory_used = HW.hw_stat(1)

  # ---- drawing ----

  # The panels, labels and the PCI list don't change between samples: they
  # are drawn once into the backdrop, and each sample only draws the figures.
  def draw(canvas)
    paint_backdrop if @backdrop_stale || @backdrop.w != width || @backdrop.h != height
    canvas.draw(@backdrop, 0, 0)
    draw_card_figures(canvas)
    draw_graph(canvas, memory_graph_rect, @memory_history, Theme::BLUE)
    draw_graph(canvas, busy_graph_rect, @busy_history, Theme.accent)
    return unless lists_visible?

    draw_task_rows(canvas)
    draw_end_button(canvas)
    draw_kernel_log(canvas, device_list_rect) if @side_tab == KERNEL_LOG
  end

  def paint_backdrop
    @backdrop = Canvas.new(width, height, Theme::WINDOW)
    @backdrop_stale = false
    CARD_LABELS.each_with_index { |label, index| draw_card_panel(@backdrop, card_rect(index), label) }
    draw_graph_panel(@backdrop, memory_graph_rect, 'Memory in use')
    draw_graph_panel(@backdrop, busy_graph_rect, 'CPU busy: time not halted')
    return unless lists_visible?

    draw_task_panel(@backdrop, task_list_rect)
    draw_side_panel(@backdrop, device_list_rect)
  end

  def memory_graph_rect = [MARGIN, graphs_top, half_width, graph_h]
  def busy_graph_rect = [MARGIN + half_width + GAP, graphs_top, half_width, graph_h]
  def task_list_rect = [MARGIN, list_top, half_width, height - list_top - MARGIN]
  def device_list_rect = [MARGIN + half_width + GAP, list_top, half_width, height - list_top - MARGIN]

  # four cards in a row, or two rows of two in a narrow window
  def card_columns = width >= 640 ? 4 : 2
  def card_width = (width - (2 * MARGIN) - ((card_columns - 1) * GAP)) / card_columns
  def cards_height = (4 / card_columns * (CARD_H + GAP)) - GAP
  def graphs_top = MARGIN + cards_height + GAP

  # a short window shows the cards and the graphs only
  def lists_visible? = height - graphs_top - MIN_GRAPH_H - GAP - MARGIN >= MIN_VISIBLE_LIST_H

  def card_rect(index)
    x = MARGIN + (index % card_columns * (card_width + GAP))
    y = MARGIN + (index / card_columns * (CARD_H + GAP))
    [x, y, card_width, CARD_H]
  end

  def draw_card_panel(canvas, rect, label)
    x, y, w, h = rect
    canvas.rrect(x, y, w, h, 10, Theme::PANEL)
    canvas.clip(x, y, w - 8, h) # long text stops at the card's edge
    canvas.text(x + 16, y + 10, label, Theme::DIM, Gfx::SMALL)
    canvas.noclip
  end

  def draw_card_figures(canvas)
    used_mb = memory_used >> 20
    total_mb = memory_total >> 20
    figures = [
      ["#{used_mb} MB", "of #{total_mb} MB mapped"],
      ["#{@busy_percent}%", "#{@fps} frames/s"],
      [uptime_text, 'since boot'],
      ["#{GC.count} runs", "#{HW.hw_stat(2)} page faults"]
    ]
    figures.each_with_index { |(value, detail), index| draw_card_figure(canvas, card_rect(index), value, detail) }
    draw_memory_bar(canvas, card_rect(0), used_mb, total_mb)
  end

  def draw_card_figure(canvas, rect, value, detail)
    x, y, w, h = rect
    canvas.clip(x, y, w - 8, h)
    canvas.text(x + 16, y + 26, value, Theme::TEXT, Gfx::TITLE)
    canvas.text(x + 16, y + 54, detail, Theme::FAINT, Gfx::SMALL)
    canvas.noclip
  end

  def draw_memory_bar(canvas, card, used_mb, total_mb)
    bar_x = card[0] + 16
    bar_y = card[1] + CARD_H - 10
    bar_w = card[2] - 32
    canvas.rrect(bar_x, bar_y, bar_w, 4, 2, Theme::BORDER)
    canvas.rrect(bar_x, bar_y, [bar_w * used_mb / [total_mb, 1].max, 4].max, 4, 2, Theme::BLUE)
  end

  def uptime_text
    seconds = Port.ticks / 100
    format('%d:%02d:%02d', seconds / 3600, (seconds / 60) % 60, seconds % 60)
  end

  def draw_graph_panel(canvas, rect, label)
    x, y, w, h = rect
    canvas.rrect(x, y, w, h, 10, Theme::PANEL)
    canvas.clip(x, y, w - 24 - canvas.text_w('100%', Gfx::BOLD), h) # room for the figure
    canvas.text(x + 16, y + 12, label, Theme::TEXT, Gfx::BOLD)
    canvas.noclip
  end

  # a scrolling line graph of percentages, the newest on the right, and the latest figure
  def draw_graph(canvas, rect, history, color)
    x, y, w, h = rect
    current = history.empty? ? '—' : "#{history[-1]}%"
    canvas.text(x + w - 16 - canvas.text_w(current, Gfx::BOLD), y + 12, current, color, Gfx::BOLD)
    plot = [x + 16, y + 40, w - 32, h - 54]
    points = curve_points(plot, history)
    shade_under(canvas, plot, points, Gfx.mix(Theme::PANEL, color, 0.22))
    draw_grid(canvas, plot)
    draw_curve(canvas, points, color)
  end

  # [x0, y0, x1, y1, ...]: the samples as points of the plot, the newest at its right edge
  def curve_points(plot, history)
    x, y, w, h = plot
    points = []
    history.each_with_index do |value, index|
      points << (x + w - ((history.size - 1 - index) * w / (HISTORY - 1)))
      points << (y + h - (value * h / 100))
    end
    points
  end

  def draw_grid(canvas, plot)
    x, y, w, h = plot
    4.times { |step| canvas.fill(x, y + (h * step / 4), w, 1, Theme::BORDER) }
    canvas.fill(x, y + h, w, 1, Theme::FAINT)
  end

  def draw_curve(canvas, points, color)
    index = 2
    while index < points.size
      canvas.line(points[index - 2], points[index - 1], points[index], points[index + 1], color)
      index += 2
    end
  end

  # The area under the curve, a column at a time, in an opaque color: blending
  # every pixel would cost more than the rest of the window.
  def shade_under(canvas, plot, points, shade)
    bottom = plot[1] + plot[3]
    index = 2
    while index < points.size
      x0 = points[index - 2]
      y0 = points[index - 1]
      x1 = points[index]
      y1 = points[index + 1]
      column = x0
      while column < x1
        top = y0 + ((y1 - y0) * (column - x0) / (x1 - x0))
        canvas.fill(column, top, 1, bottom - top, shade)
        column += 1
      end
      index += 2
    end
  end

  # ---- the task list ----

  def draw_task_panel(canvas, rect)
    x, y, w, h = rect
    canvas.rrect(x, y, w, h, 10, Theme::PANEL)
    canvas.text(x + 16, y + 12, 'Tasks', Theme::TEXT, Gfx::BOLD)
    canvas.text(x + 16, y + 40, 'PID', Theme::DIM, Gfx::SMALL)
    canvas.text(x + 64, y + 40, 'Name', Theme::DIM, Gfx::SMALL)
    canvas.text(x + w - 16 - canvas.text_w('Runs', Gfx::SMALL), y + 40, 'Runs', Theme::DIM, Gfx::SMALL)
    canvas.text(cpu_column_right(x, w) - canvas.text_w('CPU', Gfx::SMALL), y + 40, 'CPU', Theme::DIM, Gfx::SMALL)
  end

  # the right edge of the CPU column, left of the runs
  def cpu_column_right(x, w) = x + w - 96

  def draw_task_rows(canvas)
    x, _y, w, _h = task_list_rect
    @tasks.each_with_index do |task, row|
      break unless task_row_fits?(row)

      draw_task_row(canvas, task, row, x, task_row_y(row), w)
    end
  end

  def draw_task_row(canvas, task, row, x, row_y, w)
    if task.pid == @selected_pid
      canvas.rrect(x + 8, row_y, w - 16, ROW_H, 6, Theme::SELECTION)
    elsif row == @hover_row
      canvas.rrect(x + 8, row_y, w - 16, ROW_H, 6, 0x14FFFFFF)
    end
    text_y = row_y + 4
    canvas.text(x + 16, text_y, task.pid.to_s, Theme::DIM, Gfx::MONO)
    share = "#{@cpu_shares.fetch(task.pid, 0)}%"
    share_x = cpu_column_right(x, w) - canvas.text_w(share, Gfx::MONO)
    UI.text_fit(canvas, x + 64, text_y, task_label(task), share_x - x - 76, Theme::TEXT)
    canvas.text(share_x, text_y, share, Theme::TEXT, Gfx::MONO)
    runs = task.runs.to_s
    canvas.text(x + w - 16 - canvas.text_w(runs, Gfx::MONO), text_y, runs, Theme::DIM, Gfx::MONO)
  end

  # the desktop task runs the window manager and every app's tick and draw
  def task_label(task) = task.name == 'desktop' ? 'desktop (all windows)' : task.name

  def draw_end_button(canvas)
    x, y, w, h = end_button_rect
    if can_end_selected?
      canvas.button(x, y, w, h, 'End task', hot: @hover_end, primary: true)
    else
      canvas.rrect(x, y, w, h, 7, Theme::PANEL)
      canvas.rrect_line(x, y, w, h, 7, Theme::BORDER)
      canvas.text_center(x, y, w, h, 'End task', Theme::FAINT, Gfx::UI)
    end
    hint = can_end_selected? ? "pid #{@selected_pid}  •  Del ends it" : 'select a task (↑ ↓)'
    UI.text_fit(canvas, MARGIN + 16, y + 9, hint, x - MARGIN - 28, Theme::FAINT, Gfx::SMALL)
  end

  # The graphs give up height in a short window, so the task list keeps its
  # End task button; without the lists they take all the room.
  def graph_h
    return [height - graphs_top - MARGIN, 0].max unless lists_visible?

    (height - graphs_top - GAP - MIN_LIST_H - MARGIN).clamp(MIN_GRAPH_H, GRAPH_H)
  end

  def list_top = graphs_top + graph_h + GAP
  def task_row_y(row) = list_top + 60 + (row * ROW_H)
  def half_width = (width - (2 * MARGIN) - GAP) / 2

  def end_button_rect = [MARGIN + half_width - 16 - END_BUTTON_W, height - MARGIN - 44, END_BUTTON_W, 32]

  # the desktop task draws everything: ending it would freeze the screen
  def can_end_selected?
    @tasks.any? { |task| task.pid == @selected_pid && !Scheduler::SYSTEM_TASKS.include?(task.name) }
  end

  def task_row_at(x, y)
    return -1 if !lists_visible? || x < MARGIN || x >= MARGIN + half_width

    row = (y - task_row_y(0)) / ROW_H
    y >= task_row_y(0) && row < @tasks.size && task_row_fits?(row) ? row : -1
  end

  # the rows above the End task button
  def task_row_fits?(row) = task_row_y(row) + ROW_H <= height - MARGIN - 48

  def mouse(event)
    case event.kind
    when 'move' then hover(event.x, event.y)
    when 'leave' then hover(-1, -1)
    when 'down' then press(event.x, event.y)
    when 'wheel' then scroll_log(-event.wheel * 3)
    end
  end

  def hover(x, y)
    row = task_row_at(x, y)
    over_end = over_end_button?(x, y)
    tab = side_tab_at(x, y)
    return if row == @hover_row && over_end == @hover_end && tab == @hover_tab

    @backdrop_stale = true if tab != @hover_tab # the tabs are on the backdrop
    @hover_row = row
    @hover_end = over_end
    @hover_tab = tab
    invalidate
  end

  # Up and Down choose a task, Delete ends it, Tab turns to the other side panel
  def key(event)
    case event.name
    when 'up' then select_task(-1)
    when 'down' then select_task(1)
    when 'delete' then end_selected_task
    when 'tab' then show_side_tab(1 - @side_tab)
    when 'pgup' then scroll_log(8)
    when 'pgdn' then scroll_log(-8)
    else return
    end
    invalidate
  end

  def select_task(direction)
    return if @tasks.empty?

    index = selected_task_index
    index = index < 0 ? 0 : (index + direction).clamp(0, @tasks.size - 1)
    @selected_pid = @tasks[index].pid
  end

  def selected_task_index
    @tasks.each_with_index { |task, index| return index if task.pid == @selected_pid }
    -1
  end

  def over_end_button?(x, y) = lists_visible? && UI.inside?(end_button_rect, x, y)

  def press(x, y)
    tab = side_tab_at(x, y)
    if tab >= 0
      show_side_tab(tab)
    elsif over_end_button?(x, y)
      end_selected_task
    else
      row = task_row_at(x, y)
      @selected_pid = row >= 0 ? @tasks[row].pid : 0
    end
    invalidate
  end

  def end_selected_task
    return unless can_end_selected?

    task = @tasks.find { |candidate| candidate.pid == @selected_pid }
    RubyOS.sched.kill(@selected_pid)
    RubyOS.wm.notify("Ended #{task.name}") if task
    @probe_pid = 0 if @selected_pid == @probe_pid # tick starts a new probe
    @tasks = RubyOS.sched.tasks.dup
    @selected_pid = 0
  end

  # ---- the side panel: the PCI devices or the kernel's log ----

  def side_tab_rect(index)
    x, y, = device_list_rect
    [x + 10 + (index * (SIDE_TAB_W + 4)), y + 8, SIDE_TAB_W, 26]
  end

  def side_tab_at(x, y)
    return -1 unless lists_visible?

    SIDE_TABS.each_index { |index| return index if UI.inside?(side_tab_rect(index), x, y) }
    -1
  end

  def show_side_tab(index)
    @side_tab = index
    @log_back = 0
    @backdrop_stale = true
  end

  def draw_side_panel(canvas, rect)
    x, y, w, h = rect
    canvas.rrect(x, y, w, h, 10, Theme::PANEL)
    SIDE_TABS.each_with_index do |label, index|
      left, top, tab_w, tab_h = side_tab_rect(index)
      current = index == @side_tab
      canvas.rrect(left, top, tab_w, tab_h, 7, current ? 0x26FFFFFF : 0x12FFFFFF) if current || index == @hover_tab
      canvas.text_center(left, top, tab_w, tab_h, label, current ? Theme::TEXT : Theme::DIM, current ? Gfx::BOLD : Gfx::UI)
    end
    draw_devices(canvas, rect) if @side_tab == DEVICES
  end

  def log_rows = [(device_list_rect[3] - 52) / LOG_LINE_H, 1].max

  def scroll_log(lines)
    return unless @side_tab == KERNEL_LOG

    @log_back = (@log_back + lines).clamp(0, [Serial.lines.size - log_rows, 0].max)
    invalidate
  end

  # the newest lines of Serial.log that fit, each cut to the panel's width
  def draw_kernel_log(canvas, rect)
    x, y, w, = rect
    lines = Serial.lines
    return canvas.text(x + 16, y + 44, 'Nothing logged yet', Theme::FAINT, Gfx::SMALL) if lines.empty?

    rows = log_rows
    first = [lines.size - rows - @log_back, 0].max
    rows.times do |row|
      break if first + row >= lines.size

      UI.text_fit(canvas, x + 16, y + 44 + (row * LOG_LINE_H), lines[first + row], w - 36, Theme::DIM, Gfx::SMALL)
    end
    UI.scrollbar(canvas, x, y + 40, w, rows * LOG_LINE_H, first, rows, lines.size)
  end

  def draw_devices(canvas, rect)
    x, y, w, h = rect
    canvas.clip(x, y, w - 8, h)
    @devices.each_with_index do |device, row|
      row_y = y + 40 + (row * ROW_H)
      break if row_y + ROW_H > y + h

      draw_device(canvas, device, x + 16, row_y, w - 32)
    end
    canvas.noclip
  end

  # a line of PCI.scan: "00:01.0  8086:7000  Intel PIIX3 ISA bridge"
  def draw_device(canvas, device, x, y, row_w)
    address = "#{device[0, 7]}  #{device[9, 9]}"
    name = device[20, device.size - 20].to_s
    name_end = canvas.text(x, y, name == '?' ? 'Unknown device' : name, Theme::TEXT, Gfx::UI)
    address_x = x + row_w - canvas.text_w(address, Gfx::SMALL)
    canvas.text(address_x, y + 2, address, Theme::FAINT, Gfx::SMALL) if address_x > name_end + 12 # when it fits
  end
end
