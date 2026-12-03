$root = Split-Path $PSScriptRoot -Parent
$hlq = "Z89616"
$failures = 0


. "$PSScriptRoot\BankJobs.ps1"
#create/recreate customer master
$r = Submit-BankJob "$root/jcl/DEFCUST.JCL"

if ($r.Rc -ne 0){
    Write-Host "Customer master failed to be defined"
    exit 1
}
Write-Host "Customer master defined successfully"

$r = Submit-BankJob "$root/jcl/CUSTRUN.JCL"

if ($r.Rc -ne 0){
    Write-Host "Loading customer data to master file failed"
    exit 1
}
Write-Host "Masterfile loaded data successfully"

$r = Submit-BankJob "$root/jcl/NIGHTLY.JCL"

if ($r.Rc -ne 4 ){
    Write-Host "NIGHTLY expected RC 4, got $($r.RetCode)"
    exit 1
}
else{
    Write-Host "NIGHTLY got a RC 4. Downloading the output into your output folder"
    zowe.cmd jobs download output $r.jobid --directory "$root\output"
    zowe.cmd files download data-set "$hlq.BANK.TRANREJ" --file "$root\output\TRANREJ.txt"
}
function Test-Result {
    param([string]$Name, [bool]$Ok)
    if ($Ok) { Write-Host "PASS  $Name" }
    else     { Write-Host "FAIL  $Name"; $script:failures++ }
}
$sysout = "$root\output\$($r.JobId)\UPDATE\STEP30\SYSOUT.txt"
$report = "$root\output\$($r.JobId)\REPORT\STEP40\RPTOUT.txt"
Test-Result "11 transactions applied" (Select-String -Path $sysout -Pattern "RECORDS APPLIED: 00011" -SimpleMatch -Quiet)
Test-Result "12 transactions rejected" (Select-String -Path $sysout -Pattern "RECORDS REJECTED: 00012" -SimpleMatch -Quiet)
Test-Result "12 records in TRANREJ" ((Get-Content "$root\output\TRANREJ.txt").Count -eq 12)
Test-Result "Report grand total 22,194.63" (Select-String -Path $report -Pattern "22,194.63" -SimpleMatch -Quiet)

if ($failures -eq 0) {
    Write-Host "ALL CHECKS PASSED"
    exit 0
}
else {
    Write-Host "$failures CHECK(S) FAILED"
    exit 1
}