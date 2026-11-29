# Copyright 2026 Aaron Hance
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http:#www.apache.org/licenses/LICENSE-2.0
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

<# 
You need a local git-ignored localenv.json file with the following content:
{
  "virtualbox": {
    "MachineName": "your-machine-name or guid"
  }
}
#>

param (
  [Parameter(Mandatory=$true)]
  [ValidateSet('up', 'down')]
  [String]$Command
)

$Config = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../localenv.json') | ConvertFrom-Json
$MachineName = $Config.virtualbox.MachineName
$LogLocation = $Config.virtualbox.LogLocation
$LogOutputEnabled = $LogLocation -ne $null

if ($Command -eq 'up') {

  if($LogOutputEnabled) {
    Clear-Content $LogLocation
  }

  $MonitorJob = Start-Job -ArgumentList $MachineName -ScriptBlock {
    param($MachineName)
    Write-Output "Starting $MachineName"
    VBoxManage.exe startvm $MachineName
    $running=$true
    while($running) {
      $status=(VBoxManage.exe list runningvms)
      if($status) {
        $running=$status.contains($MachineName)
      } else {
        $running=$false
      }
    }
  }
  
  if($LogOutputEnabled) {
    $LogJob = Start-Job -ArgumentList $LogLocation -ScriptBlock {
      param($LogLocation)
      Get-Content -Path $LogLocation -Wait
    }
  }

  while($MonitorJob.State -eq 'Running') {
    if($LogOutputEnabled) {
      Receive-Job $LogJob
    }
    Receive-Job $MonitorJob
  }
  Get-Job | Stop-Job | Remove-Job -Force
} elseif ($Command -eq 'down') {
  Write-Output "Stopping $MachineName"
  VBoxManage.exe controlvm $MachineName poweroff
}