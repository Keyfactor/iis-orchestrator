function Remove-KeyfactorIISSiteBinding {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param (
        [Parameter(Mandatory = $true)]
        [string]$SiteName,
        
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$BindingInfo,
        
        [Parameter(Mandatory = $false)]
        [System.Nullable[bool]]$UseIISDrive = $null
    )

    # Auto-detect IIS Drive availability if not explicitly provided
    if ($null -eq $UseIISDrive) {
        $UseIISDrive = Test-IISDrive
    }

    Write-Information "[VERBOSE] Removing existing bindings matching: $BindingInfo on site $SiteName (treats blank IP and '*' as equivalent, mimics IIS replace behavior)"

    $targetIP, $targetPort, $targetHost = $BindingInfo -split ':', 3

    try {
        if ($UseIISDrive) {
            Write-Information "[VERBOSE] Using IIS Drive to remove binding"
            $sitePath = "IIS:\Sites\$SiteName"
            $site = Get-Item $sitePath
            $httpsBindings = $site.Bindings.Collection | Where-Object {
                $bindIP, $bindPort, $bindHost = $_.bindingInformation -split ':', 3
                $_.protocol -eq "https" -and
                    $bindPort -eq $targetPort -and
                    $bindHost -eq $targetHost -and
                    (Test-BindingIPEquivalent -IPAddress1 $bindIP -IPAddress2 $targetIP)
            }

            foreach ($binding in $httpsBindings) {
                $bindingInfo = $binding.GetAttributeValue("bindingInformation")
                $protocol = $binding.protocol

                Write-Information "[VERBOSE] Removing binding: $bindingInfo ($protocol)"
                Remove-WebBinding -Name $SiteName -BindingInformation $bindingInfo -Protocol $protocol -Confirm:$false
                Write-Information "[VERBOSE] Successfully removed binding"
            }
        }
        else {
            Write-Information "[VERBOSE] Using Web Administration assembly to remove binding"
            # ServerManager fallback
            Add-Type -Path "$env:windir\System32\inetsrv\Microsoft.Web.Administration.dll"
            $iis = New-Object Microsoft.Web.Administration.ServerManager
            $site = $iis.Sites[$SiteName]

            $httpsBindings = $site.Bindings | Where-Object {
                $bindIP, $bindPort, $bindHost = $_.BindingInformation -split ':', 3
                $_.Protocol -eq "https" -and
                    $bindPort -eq $targetPort -and
                    $bindHost -eq $targetHost -and
                    (Test-BindingIPEquivalent -IPAddress1 $bindIP -IPAddress2 $targetIP)
            }

            foreach ($binding in $httpsBindings) {
                Write-Information "[VERBOSE] Removing binding: $($binding.BindingInformation)"
                $site.Bindings.Remove($binding)
                Write-Information "[VERBOSE] Successfully removed binding"
            }
            
            $iis.CommitChanges()
            Write-Information "[VERBOSE] Committed changes to IIS"
        }

        return New-KeyfactorResult -Status Success -Code 0 -Step RemoveBinding -Message "Successfully removed existing bindings"
    }
    catch {
        $errorMessage = "Error removing existing binding: $($_.Exception.Message)"
        Write-Warning $errorMessage
        return New-KeyfactorResult -Status Error -Code 201 -Step RemoveBinding -ErrorMessage $errorMessage
    }
}