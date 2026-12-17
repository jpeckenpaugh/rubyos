# The apps of the start menu and the desktop. To add one: require its file
# here, add its name to NAMES and a line to make.
require_relative 'terminal'
require_relative 'terminal_network'
require_relative 'text_buffer'
require_relative 'ruby_highlighter'
require_relative 'output_log'
require_relative 'code'
require_relative 'share_link'
require_relative 'music'
require_relative 'files'
require_relative 'calculator'
require_relative 'system_monitor'
require_relative 'clock'
require_relative 'paint'
require_relative 'notes'
require_relative 'gem_miner'
require_relative 'chess'
require_relative 'checkers'
require_relative 'color_cube'
require_relative 'theseus'
require_relative 'rock_paper_scissors'
require_relative 'ruby_run'
require_relative 'tic_tac_toe'
require_relative 'byte_y_mice'
require_relative 'lodolite_games'
require_relative 'weather_report'
require_relative 'weather_icon'
require_relative 'weather'
require_relative 'terminal_capture'
require_relative 'wire'
require_relative 'race'
require_relative 'settings'
require_relative 'about'
require_relative 'installed_apps'
require_relative 'live_examples'
require_relative 'code_live'
require_relative 'terminal_live'
require_relative 'xray_listing'
require_relative 'xray'
require_relative 'tour'
require_relative 'tour_script'
require_relative 'tour_demo'
require_relative 'welcome'

module Apps
  # "System Monitor", not "Monitor": Spinel takes the bare name for Ruby's Monitor class
  NAMES = ['Terminal', 'Code', 'Files', 'Music', 'Calculator', 'System Monitor', 'Clock', 'Paint',
           'Notes', 'Gem Miner', 'Chess', 'Checkers', 'Color Cube', 'Theseus', 'Rock Paper Scissors',
           'Ruby Run', 'Lodolite Games', 'Tic-Tac-Toe', 'Byte-Y-Mice', 'Weather', 'Wire', 'Race',
           'X-ray', 'Settings', 'About', 'Welcome'].freeze
  GROUPED_IN_LAUNCHER = LodoliteGames::GAME_NAMES

  def self.make(name)
    case name
    when 'Terminal' then Terminal.new
    when 'Code' then Code.new
    when 'Files' then Files.new
    when 'Music' then Music.new
    when 'Calculator' then Calculator.new
    when 'System Monitor' then SystemMonitor.new
    when 'Clock' then ClockApp.new
    when 'Paint' then Paint.new
    when 'Notes' then Notes.new
    when 'Gem Miner' then GemMiner.new
    else make_games(name)
    end
  end

  def self.make_games(name)
    case name
    when 'Chess' then Chess.new
    when 'Checkers' then Checkers.new
    when 'Color Cube' then ColorCube.new
    when 'Theseus' then Theseus.new
    when 'Rock Paper Scissors' then RockPaperScissors.new
    when 'Ruby Run' then RubyRun.new
    when 'Lodolite Games' then LodoliteGames.new
    when 'Tic-Tac-Toe' then TicTacToe.new
    when 'Byte-Y-Mice' then ByteYMice.new
    when 'Weather' then Weather.new
    when 'Wire' then Wire.new
    when 'Race' then Race.new
    else make_more(name)
    end
  end

  def self.make_more(name)
    case name
    when 'X-ray' then Xray.new
    when 'Settings' then Settings.new
    when 'About' then About.new
    when 'Welcome' then Welcome.new
    end
  end
end
