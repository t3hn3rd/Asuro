# Service Mailbox Filesystem

The Settings notification mailbox is mounted at `/dev/service/cfgd`.
The Settings app opens `post` for writing. The daemon holds the single
open `inbox` handle and waits on it with `AwaitChange` using `csObject`.

Each write at offset zero enqueues one message. The message is the section
ID, a zero byte, and the item ID. The item ID runs to the end of the write.
Both IDs must be nonempty. The filesystem transfers up to 64 bytes per
message. The daemon validates the IDs and the resulting topic name.

Each read at offset zero consumes one complete message in FIFO order.
An empty inbox returns zero bytes. A buffer too small for the head message
returns an error and leaves it queued. A full inbox rejects new writes.
Closing the inbox discards pending notifications and makes further writes
fail until a reader opens it again. Process teardown closes the handle.
