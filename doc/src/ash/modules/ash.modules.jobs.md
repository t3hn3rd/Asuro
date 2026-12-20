# ash.modules.jobs

Registers job commands and aliases in `Ash.Core`. The commands use the [portable job manager](../ash.jobs.md) and the common parameter binder.

| Command | Supported parameters | Alias |
| --- | --- | --- |
| Start-Job | ScriptBlock | sajb |
| Get-Job | Id, Job | gjb |
| Receive-Job | Id, Job, Wait, Keep | rcjb |
| Wait-Job | Id, Job | wjb |
| Stop-Job | Id, Job, PassThru | spjb |
| Remove-Job | Id, Job, Force | rjb |

The trailing `&` operator also launches a command or pipeline as a background job. A simple variable assignment captures its job object, including ID, name, state, command and whether collected output is available. Job management commands accept a numeric ID, a job object, or job objects from the object pipeline. `Get-Job` without a selector lists the session's jobs.

Examples

```powershell
$job = Write-Output "hello from background" &
Get-Job
Receive-Job -Id $job.Id -Wait
Remove-Job -Id $job.Id

$job = Start-Job { Write-Output "hello from script" }
Get-Job | Wait-Job | Receive-Job
```

Jobs run with independent interpreter state and inherited process environment and working directory. Output is collected as text, and arbitrary parent variables, functions, module state and PowerShell-specific job providers remain compatibility work.

Stop-Job and Remove-Job use ShouldProcess for each selected job ID. Confirmation decisions can apply to all matching jobs in the current invocation.
