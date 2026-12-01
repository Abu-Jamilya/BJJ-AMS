# frozen_string_literal: true
Encoding.default_external = Encoding::UTF_8
File.umask(0077)
require_relative 'app/web'

dir = ENV.fetch('NU_AMS_DATA',File.expand_path('~/Library/Application Support/NU Grappling AMS'))
port = Integer(ENV.fetch('NU_AMS_PORT','4781'))
if ARGV[0] == 'restore'
  abort 'Provide a path to a backup file.' unless ARGV.size == 2
  store = Club::Store.new(dir, recovery: true)
  begin
    name = store.restore(ARGV[1])
    puts 'Journal restored.'
    puts "Previous database saved to #{name}" if name
  ensure
    store.close
  end
  exit
end

begin
  # Bind first so a second launch can reopen an already-running workspace.
  server = WEBrick::HTTPServer.new(BindAddress:'127.0.0.1', Port:port, AccessLog:[],
    Logger:WEBrick::Log.new($stderr,WEBrick::Log::WARN),
    StartCallback: proc {
      puts "NU Grappling AMS · http://127.0.0.1:#{port}"
      puts 'Keep this window open while using the app. Press Control+C to stop.'
      system('/usr/bin/open',"http://127.0.0.1:#{port}") if ARGV.include?('--open')
    })
rescue Errno::EADDRINUSE
  require 'net/http'
  url = URI("http://127.0.0.1:#{port}/health")
  http = Net::HTTP.new(url.host,url.port,nil)
  http.open_timeout = http.read_timeout = 2
  if (http.get(url.path).body rescue nil) == 'NU_GRAPPLING_AMS_V1' && ARGV.include?('--open')
    system('/usr/bin/open',"http://127.0.0.1:#{port}")
    exit
  end
  abort "Port #{port} is busy. Set NU_AMS_PORT to choose a different port."
end
begin
  store = Club::Store.new(dir)
  app = Club::Web.new(store,port)
  server.mount_proc('/') { |req,res| app.call(req,res) }
  %w[INT TERM].each { |sig| trap(sig) { server.shutdown } }
  server.start
ensure
  store.close if store
end
