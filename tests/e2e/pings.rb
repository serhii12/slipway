# Stands in for Healthchecks.io and the OTLP backend: answers 200 and logs each request.
require "socket"
s = TCPServer.new("0.0.0.0", 9100)
$stdout.sync = true
loop { c = s.accept; l = c.gets.to_s; while (h = c.gets) && h != "\r\n"; end; puts "#{Time.now.utc} #{l.strip}"; c.write "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK"; c.close }
