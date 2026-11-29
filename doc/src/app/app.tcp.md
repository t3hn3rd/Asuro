# app.tcp

The TCP terminal commands use `/dev/net/protocol/tcp` for socket operations.

- `TCPLISTEN <port>` accepts connections, displays received bytes on
  stdout, and echoes them over the accepted connection.
- `TCPCONNECT <ip> <port>` opens an outbound connection, sends
  `Hello, World!`, and displays the reply.
- `TCPHTTP <ip> [port]` sends an HTTP/1.0 GET and displays the
  response. The default port is 80.

The commands keep an owning socket handle open for the duration of the
operation. They use `AwaitChange` for connection and receive readiness.
