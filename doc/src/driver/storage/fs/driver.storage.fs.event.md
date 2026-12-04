# driver.storage.fs.event

Mounts the event bus as a device-less filesystem at `/dev/event` directly after VFS initialisation. The driver owns the namespace, retained state, and inboxes, with synchronous routing available during boot. Creating a directory at the mount root creates a process-owned endpoint with flat `pub` and `sub` directories and a `queue` file. The mount root lists up to 64 registered endpoints with names of at most 63 characters. Process cleanup releases owned endpoints, and deleting an endpoint directory releases it if the caller owns it.

Create a declaration under `pub` and write `retained` or `transient` to activate it. Create a subscription under `sub` to register a qualified name or wildcard pattern. Queue writes publish one local topic name. Queue reads consume one qualified topic name and return zero bytes when the queue is empty. A zero-length `overflow` file appears if the inbox overwrites an unread record. The file remains visible for the endpoint's lifetime while acknowledgement is under design.

Call `AwaitChange(queue, csObject, revision, deadline)` to wait until an event is readable. Initialise `revision` to zero for a queue. Publication and retained replay wake waiters. The event remains queued until a successful read consumes it.

Files creates folders and files in the same worker process, so it can create declarations and subscriptions inside an endpoint it created. The empty write used by Files after creation leaves a declaration inactive and leaves a subscription unchanged.

For manual testing, the owner can create an empty `override` file beside `queue`. This makes the endpoint unowned immediately. Other processes, including Notepad, can then manage its declarations and subscriptions, read and write its queue, or delete the endpoint. The override lasts until the endpoint is deleted or the system reboots. Closing Files leaves an unowned endpoint available. Topic declarations and queue limits still apply.

Subscription wildcards match zero or more characters within their side of the colon. Declarations and subscriptions are allocated on demand, and each inbox holds 32 records. A new subscription replays matching retained publications if the replay fits in the inbox.

See the [event bus plan](../../../../planning/event-bus.md) for the queue contract and registry integration.
