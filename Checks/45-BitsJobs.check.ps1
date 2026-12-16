# Check definition of the ScriptBlock kind: BITS jobs that are stuck.
# Source: Microsoft Learn, "Life cycle of a BITS job" and BG_JOB_STATE: a job in the Error state is not tried again; a job in
# the TransientError state is tried again until its time limit. Get-BitsTransfer -AllUsers lists the jobs of all accounts.
# Remove-BitsTransfer cancels a job and deletes its temporary files. An administrator cannot change a job of the system
# account, which has a higher integrity level; a scheduled task of the system account can ("BITS Security, Tokens, and
# Administrator Accounts").
@{
    Id = 'BitsJobs'
    Name = 'Stuck BITS Jobs'
    ColumnTitle = 'BITS Jobs'
    Description = 'Finds BITS transfer jobs in the Error or TransientError state that did not change for a long time.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # MinAgeHours: a job counts when its last change is older than this number of hours.
    Settings = @{
        MinAgeHours = 24
    }
    RepairDescription = 'Cancel the stuck jobs with Remove-BitsTransfer. The program that made a job can make it again.'

    Test = {
        param([hashtable]$Settings)
        $intHours = 24
        if ($Settings.ContainsKey('MinAgeHours')) { $intHours = [int]$Settings['MinAgeHours'] }
        try {
            $arrJob = @(Get-BitsTransfer -AllUsers -ErrorAction Stop)
        } catch {
            return [pscustomobject]@{
                Status = 'Error'
                Message = 'The list of BITS jobs did not answer.'
                ErrorText = [string]$_.Exception.Message
                CanRepair = $false
            }
        }
        $dtmLimit = (Get-Date).AddHours(-$intHours)
        $arrStuck = @($arrJob | Where-Object -FilterScript { (@('Error', 'TransientError') -contains [string]$_.JobState) -and ($_.ModificationTime -le $dtmLimit) })
        if ($arrStuck.Count -eq 0) {
            return [pscustomobject]@{
                Status = 'Healthy'
                Message = ('No stuck BITS job. Jobs on the computer: {0}.' -f $arrJob.Count)
                CanRepair = $false
            }
        }
        $arrText = @($arrStuck | Select-Object -First 10 | ForEach-Object -Process { '{0} ({1}, {2}, since {3:yyyy-MM-dd HH:mm})' -f $_.DisplayName, $_.JobState, $_.OwnerAccount, $_.ModificationTime })
        [pscustomobject]@{
            Status = 'Issue'
            Message = ('Stuck BITS jobs: {0}: {1}.' -f $arrStuck.Count, ($arrText -join '; '))
            CanRepair = $true
            JobCount = $arrStuck.Count
        }
    }

    Repair = {
        param([hashtable]$Settings)
        $intHours = 24
        if ($Settings.ContainsKey('MinAgeHours')) { $intHours = [int]$Settings['MinAgeHours'] }
        $dtmLimit = (Get-Date).AddHours(-$intHours)
        $sbStuck = {
            Get-BitsTransfer -AllUsers -ErrorAction Stop | Where-Object -FilterScript { (@('Error', 'TransientError') -contains [string]$_.JobState) -and ($_.ModificationTime -le $dtmLimit) }
        }
        try {
            $arrStuck = @(& $sbStuck)
        } catch {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = 'The list of BITS jobs did not answer.'
                ErrorText = [string]$_.Exception.Message
            }
        }
        if ($arrStuck.Count -eq 0) {
            return [pscustomobject]@{ Status = 'Healthy'; Message = 'No stuck BITS job.' }
        }
        if ($Settings.WhatIf) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = ('What if: cancel {0} BITS jobs: {1}.' -f $arrStuck.Count, (($arrStuck | ForEach-Object -Process { $_.DisplayName }) -join ', '))
            }
        }
        $listError = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($objJob in $arrStuck) {
            try {
                Remove-BitsTransfer -BitsJob $objJob -ErrorAction Stop
            } catch {
                $listError.Add(('{0}: {1}' -f $objJob.DisplayName, $_.Exception.Message))
            }
        }
        $arrLeft = @(& $sbStuck)
        if ($arrLeft.Count -gt 0) {
            # The jobs that are left belong to an account that an administrator session cannot change.
            $strTask = 'ClientHealth-BitsJobs'
            $strId = @($arrLeft | ForEach-Object -Process { "'{0}'" -f $_.JobId }) -join ','
            $strCommand = 'Get-BitsTransfer -AllUsers | Where-Object -FilterScript {{ @({0}) -contains [string]$_.JobId }} | Remove-BitsTransfer' -f $strId
            try {
                $strEncoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($strCommand))
                $objTaskAction = New-ScheduledTaskAction -Execute (Join-Path -Path $env:windir -ChildPath 'System32\WindowsPowerShell\v1.0\powershell.exe') -Argument "-NoProfile -EncodedCommand $strEncoded"
                [void](Register-ScheduledTask -TaskName $strTask -Action $objTaskAction -User 'SYSTEM' -Force -ErrorAction Stop)
                Start-ScheduledTask -TaskName $strTask -ErrorAction Stop
                for ($intTry = 0; ($intTry -lt 30) -and ($arrLeft.Count -gt 0); $intTry++) {
                    Start-Sleep -Seconds 2
                    $arrLeft = @(& $sbStuck)
                }
            } catch {
                $listError.Add([string]$_.Exception.Message)
            } finally {
                Unregister-ScheduledTask -TaskName $strTask -Confirm:$false -ErrorAction SilentlyContinue
            }
        }
        if ($arrLeft.Count -gt 0) {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = ('{0} stuck BITS jobs are left.' -f $arrLeft.Count)
                ErrorText = ($listError -join ' | ')
            }
        }
        [pscustomobject]@{
            Status = 'Repaired'
            Message = ('Cancelled {0} BITS jobs.' -f $arrStuck.Count)
        }
    }
}
