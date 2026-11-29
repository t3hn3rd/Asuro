# svc.netd.icmp

The ICMP layer replies to IPv4 echo requests and matches incoming replies
and errors to outstanding echo requests.

Open `/dev/net/protocol/icmp/echo` read/write. Write a dotted-decimal IPv4
address at offset zero, wait for readability with `AwaitChange`, and read
the result at offset zero. Results are `reply <milliseconds>`,
`timeout`, `unreachable`, or `ttl expired`. Reading the complete result
makes the handle ready for another request. Closing the handle cancels
its outstanding request. Requests expire after five seconds.
