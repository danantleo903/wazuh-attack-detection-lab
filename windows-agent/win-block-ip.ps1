$inputJson = [Console]::In.ReadLine()
$logFile = "C:\Program Files (x86)\ossec-agent\active-response\active-responses.log"

try {
    $data = $inputJson | ConvertFrom-Json
    $srcIp = $data.parameters.alert.data.srcip
    $command = $data.command

    if ($command -eq "add" -and $srcIp) {
        netsh advfirewall firewall add rule name="wazuh-block-$srcIp" dir=in action=block remoteip=$srcIp
        Add-Content -Path $logFile -Value "$(Get-Date) Blocked $srcIp"
    }
} catch {
    Add-Content -Path $logFile -Value "$(Get-Date) ERROR: $_"
}
