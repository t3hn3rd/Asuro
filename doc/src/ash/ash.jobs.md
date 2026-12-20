# ash.jobs

Maintains an arena-owned list of session background jobs identified by increasing numeric IDs. A job uses an independent interpreter process started by the host with its command source, inherited working directory and environment. Input is closed, and stdout and stderr are collected into bounded chunks. The child can continue running while its parent displays the interactive prompt or executes another command.

Background output is drained during interactive input waits, script execution and foreground native pipelines. Retained output storage is limited to 64 KiB per job and 256 KiB across the session. If storage or allocation is exhausted, the job is cancelled, marked failed and its previously collected output remains available. Receiving a job releases collected chunks unless the caller requests that they be kept.

Finished jobs retain their metadata and output until removal. Stopping a job cancels its child and drains remaining output; removing a running job requires force. Session shutdown releases all job resources, including live child processes.

Job output crosses the child interpreter's standard streams and is exposed as text-line results by the job cmdlets. Full object serialization and PowerShell job scope capture remain compatibility work.
