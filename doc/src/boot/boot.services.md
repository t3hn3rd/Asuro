# boot.services

The service bootstrap step runs after `proc.virtual` publishes the built-in executables and registers its file-dispatch handler. It dispatches `/bin/svc/regd`, attaches an exit check to the returned process, and then dispatches `/bin/svc/svcd`. Failure to launch either process or an unexpected exit of the registry causes a kernel panic. The registry handles fatal discovery and mount failures. The [controller](../svc/svc.svcd.md) waits for registry discovery in scheduled process context.
