# svc.dnsd.resolver

The resolver sends recursive IPv4 address queries over UDP port 53.
Each lookup owns a VFS UDP binding for its duration. The resolver checks
the response source, transaction ID and question before using an answer.
It reads compressed DNS names and follows CNAMEs supplied in the answer,
using the lowest TTL along the selected answer chain.

By default, queries try up to four configured nameservers and allow one
second per server. The DNS registry settings control both limits. DNS
uses UDP in this implementation. Truncated responses are
retried with the next server. The wire format follows
[RFC 1035](https://www.rfc-editor.org/rfc/rfc1035.html).
