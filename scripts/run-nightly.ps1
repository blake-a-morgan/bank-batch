$root = Split-Path $PSScriptRoot -Parent
$hlq = "Z89616"

. "$PSScriptRoot\BankJobs.ps1"

$r = Submit-BankJob "$root/jcl/NIGHTLY.JCL"

if ($null -ne $r.Rc -and $r.Rc -le 4 ){
    zowe.cmd jobs download output $r.jobid --directory "$root\output"
    zowe.cmd files download data-set "$hlq.BANK.TRANREJ" --file "$root\output\TRANREJ.txt"
    if ($r.Rc -eq 0){
        Write-Host "All transactions applied"
    }
    else {
        Write-Host "completed with rejects - review output\TRANREJ.txt"
    }
    exit 0
}
else{
    zowe.cmd jobs download output $r.jobid --directory "$root\output"
    Write-Host "stream failed, check the spool for job $($r.jobid), consider running restore. "
    exit 1
}