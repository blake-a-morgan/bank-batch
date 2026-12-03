function Submit-BankJob {
    param([string]$JclPath)

    $result = zowe.cmd zos-jobs submit local-file "$JclPath" --wait-for-output --rfj | ConvertFrom-Json
    $jobId = $result.data.jobid
    $jobname = $result.data.jobname 
    $retcode = $result.data.retcode 

    
    if ($retcode -match '^CC (\d{4})$'){
        $code = [int]$Matches[1]
        
    }
    else {
        $code = $null
    }
    Write-Host "Your result for $jobname $jobId is $retcode"
    
    [PSCustomObject]@{ JobId = $jobId; RetCode = $retcode; Rc = $code }
}