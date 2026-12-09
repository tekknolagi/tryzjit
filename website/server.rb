#!/usr/bin/env ruby
# frozen_string_literal: true

require 'socket'
require 'json'
require 'tmpdir'
require 'fileutils'
require 'open3'
require 'cgi/escape'

STATIC_DIR = File.join(__dir__)

def escape_mir_opcodes(func)
  (func['passes'] || []).each do |pass|
    (pass.dig('mir', 'blocks') || []).each do |block|
      (block['instructions'] || []).each do |insn|
        opcode = insn['opcode']
        next unless opcode.is_a?(String)
        insn['opcode'] = CGI.escapeHTML(opcode)
      end
    end
  end
  func
end

def handle_execute(body)
  timestamp = (Time.now.to_f * 1_000_000_000).to_i
  file_name = "#{timestamp}_#{Process.pid}.rb"
  file_path = File.join("/tmp", file_name)

  parsed = JSON.parse(body)
  code = parsed['code']
  call_threshold = parsed['callThreshold'] || 2

  puts "Writing body of request to #{file_path}"
  File.open(file_path, "w") do |file|
    file.puts(code)
  end

  stdout_and_stderr_s, status = Open3.capture2e(
    "ruby",
    "--zjit",
    "--zjit-call-threshold=#{call_threshold}",
    "--zjit-dump-hir-iongraph",
    file_path
  )

  if status.exitstatus != 0
    puts "Failed compile of #{file_path}, bailing"
    raise stdout_and_stderr_s
  end

  output_dir = "/tmp/zjit-iongraph-#{status.pid}"

  if !Dir.exist?(output_dir)
    raise "No output directory found"
  end

  functions = []

  Dir.foreach(output_dir) do |entry|
    next if entry == '.' || entry == '..'
    file_path = File.join(output_dir, entry)
    functions << File.read(file_path)
  end

  functions.map! { |f| escape_mir_opcodes(JSON.parse(f)) }
  # Sort user-defined functions first; builtins and gem functions last
  functions.sort_by! do |func|
    name = func['name'] || ''
    name.include?(file_name) ? 0 : 1
  end

  puts "Found #{output_dir} with #{functions.length} function(s)"

  result = {
    functions: functions,
    version: 1
  }

  puts "Cleaning up #{output_dir}, #{file_path}"
  FileUtils.rm_rf(output_dir)
  FileUtils.rm_rf(file_path)

  [200, { 'Content-Type' => 'application/json' }, JSON.generate(result)]
rescue => e
  [500, { 'Content-Type' => 'application/json' }, JSON.generate({ error: CGI.escapeHTML(e.message) })]
end

def serve_static_file(path)
  file_path = File.join(STATIC_DIR, path == '/' ? 'index.html' : path)

  return [404, { 'Content-Type' => 'text/plain' }, 'Not Found'] unless File.exist?(file_path)

  content = File.read(file_path)
  content_type = case File.extname(file_path)
  when '.html' then 'text/html'
  when '.js' then 'application/javascript'
  when '.mjs' then 'text/javascript'
  when '.wasm' then 'application/wasm'
  when '.css' then 'text/css'
  when '.json' then 'application/json'
  else 'application/octet-stream'
  end

  [200, { 'Content-Type' => content_type }, content]
rescue => e
  [500, { 'Content-Type' => 'text/plain' }, "Error: #{e.message}"]
end

def handle_request(request_line, headers, body)
  method, path, _ = request_line.split(' ')

  path = path.split('?').first

  if method == 'POST' && path == '/execute'
    handle_execute(body)
  elsif method == 'GET'
    serve_static_file(path)
  else
    [405, { 'Content-Type' => 'text/plain' }, 'Method Not Allowed']
  end
end

$shutdown = false
server = TCPServer.new('0.0.0.0', 8081)
puts "Listening on http://0.0.0.0:8081"

trap('INT') do
  puts "\nShutting down..."
  $shutdown = true
end

loop do
  break if $shutdown

  readable, = IO.select([server], nil, nil, 1)
  next unless readable

  client = server.accept

  Thread.new(client) do |conn|
    begin
      request_line = conn.gets
      next unless request_line

      headers = {}
      while (line = conn.gets) && line.strip != ''
        key, value = line.split(':', 2)
        headers[key.strip] = value.strip if key && value
      end

      headers = headers.transform_keys(&:downcase)

      body = ''
      if headers['content-length']
        body = conn.read(headers['content-length'].to_i)
      end

      status, response_headers, response_body = handle_request(request_line, headers, body)

      conn.print "HTTP/1.1 #{status} OK\r\n"
      response_headers.each do |key, value|
        conn.print "#{key}: #{value}\r\n"
      end
      conn.print "content-length: #{response_body.bytesize}\r\n"
      conn.print "\r\n"
      conn.print response_body
    rescue => e
      puts "Error handling request: #{e.message}"
      begin
        conn.print "HTTP/1.1 500 Internal Server Error\r\n\r\n#{e.message}"
      rescue
      end
    ensure
      conn.close
    end
  end
end
