function New-KeyfactorIISSiteBinding {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param (
        [Parameter(Mandatory = $true)]
        [string]$SiteName,
        [string]$IPAddress = "*",
        [int]$Port = 443,
        [AllowEmptyString()]
        [string]$Hostname = "",
        [ValidateSet("http", "https")]
        [string]$Protocol = "https",
        [ValidateScript({
            if ($Protocol -eq 'https' -and [string]::IsNullOrEmpty($_)) {
                throw "Thumbprint is required when Protocol is 'https'"
            }
            $true
        })]
        [string]$Thumbprint,
        [string]$StoreName = "My",
        [int]$SslFlags = 0
    )

    Write-Information "Entering PowerShell Script: New-KFIISSiteBinding" -InformationAction SilentlyContinue
    Write-Information "[VERBOSE] Parameters: $(($PSBoundParameters.GetEnumerator() | ForEach-Object { "$($_.Key): '$($_.Value)'" }) -join ', ')"

    try {

        # Normalize a whitespace-only IP (e.g. a single space) to a true empty string.
        # A literal space written into bindingInformation is rejected by IIS ("invalid
        # value") and has also been observed to cause Object Reference errors from
        # New-WebBinding. An explicitly empty IP Address supplied by the job/store type
        # is honored as-is below - it is never coerced to '*'; only the '*' default (see
        # Step 1b below) is eligible to be overridden back down to blank when preserving
        # a legacy binding.
        if ([string]::IsNullOrWhiteSpace($IPAddress) -and $IPAddress -ne '*') {
            $IPAddress = ''
        }

        # Step 1: Perform verifications and get management info
        # Check SslFlags
        $sslValidationResult = Test-ValidSslFlags -Flags $SslFlags
        if (-not $sslValidationResult.IsValid) {
            return New-KeyfactorResult -Status Error -Code 400 -Step "SSL Validation" -ErrorMessage $sslValidationResult.Message
        }

        $managementInfo = Get-IISManagementInfo -SiteName $SiteName
        if (-not $managementInfo.Success) {
            return $managementInfo.Result
        }

        # Step 1b: Preserve a legacy blank-IP binding across renewals.
        # When the job did not explicitly request a specific IP (i.e. it is using the
        # '*' default) and an existing binding already matches this Port+Host+Protocol
        # with a blank/null stored IP, keep it blank for the replacement instead of
        # converging it onto '*'. Microsoft has indicated some customers cannot update
        # their Store Type's default IP away from blank, and existing IIS servers with
        # blank-IP bindings must continue to work without manual intervention.
        if ($IPAddress -eq '*') {
            $existingIP = $null

            if ($managementInfo.UseIISDrive) {
                $site = Get-Item "IIS:\Sites\$SiteName" -ErrorAction SilentlyContinue
                $existingBinding = $site.Bindings.Collection | Where-Object {
                    $bindIP, $bindPort, $bindHost = $_.bindingInformation -split ':', 3
                    $_.protocol -eq $Protocol -and $bindPort -eq "$Port" -and $bindHost -eq $Hostname
                } | Select-Object -First 1

                if ($existingBinding) {
                    $existingIP, $null, $null = $existingBinding.bindingInformation -split ':', 3
                }
            }
            else {
                Add-Type -Path "$env:windir\System32\inetsrv\Microsoft.Web.Administration.dll"
                $iis = New-Object Microsoft.Web.Administration.ServerManager
                $site = $iis.Sites[$SiteName]
                $existingBinding = $site.Bindings | Where-Object {
                    $bindIP, $bindPort, $bindHost = $_.BindingInformation -split ':', 3
                    $_.Protocol -eq $Protocol -and $bindPort -eq "$Port" -and $bindHost -eq $Hostname
                } | Select-Object -First 1

                if ($existingBinding) {
                    $existingIP, $null, $null = $existingBinding.BindingInformation -split ':', 3
                }
            }

            if ($existingBinding -and [string]::IsNullOrWhiteSpace($existingIP)) {
                Write-Information "[VERBOSE] Existing binding for Port=$Port, Host='$Hostname' has a blank IP address; preserving it instead of converging to '*'."
                $IPAddress = ''
            }
        }

        # Step 2: Remove existing HTTPS bindings for this binding info
        # Note: Remove-KeyfactorIISSiteBinding now matches IP addresses using normalized
        # comparison (treats a blank/empty IP and '*' as equivalent), so legacy bindings
        # created with a blank IP are correctly found and removed here even when $IPAddress
        # above was preserved as blank rather than '*'. The replacement binding added below
        # uses $IPAddress as resolved in Step 1b, so a legacy blank-IP binding is replaced
        # with another blank-IP binding instead of being converged onto '*'.
        $searchBindings = "${IPAddress}:${Port}:${Hostname}"
        Write-Information "[VERBOSE] Removing existing HTTPS bindings for: $searchBindings"
    
        $removalResult = Remove-KeyfactorIISSiteBinding -SiteName $SiteName -BindingInfo $searchBindings -UseIISDrive $managementInfo.UseIISDrive
        if ($removalResult.Status -eq 'Error') {
            return $removalResult
        }

        # Step 3: Determine SslFlags supported by Microsoft.Web.Administration
        if ($SslFlags -gt 3) {
            Write-Information "[VERBOSE] SslFlags value $SslFlags exceeds managed API range (0-3). Applying reduced flags for creation."
            $SslFlagsApplied = ($SslFlags -band 3)
        } else {
            $SslFlagsApplied = $SslFlags
        }

        # Step 4: Add the new binding with the reduced flag set
        Write-Information "[VERBOSE] Adding new binding with SSL certificate (SslFlagsApplied=$SslFlagsApplied)"
    
        $addParams = @{
            SiteName    = $SiteName
            Protocol    = $Protocol
            IPAddress   = $IPAddress
            Port        = $Port
            Hostname    = $Hostname
            Thumbprint  = $Thumbprint
            StoreName   = $StoreName
            SslFlags    = $SslFlagsApplied
            UseIISDrive = $managementInfo.UseIISDrive
        }
    
        $addResult = Add-IISBindingWithSSL @addParams

        if ($addResult.Status -eq 'Error') {
            return $addResult
        }

        # Step 5: If extended flags, update via appcmd.exe
        if ($SslFlags -gt 3) {
            Write-Information "[VERBOSE] Applying full SslFlags=$SslFlags via appcmd"

            $appcmd = Join-Path $env:windir "System32\inetsrv\appcmd.exe"

            # Escape any single quotes in hostname
            $safeHostname = $Hostname -replace "'", "''"
            $bindingInfo = "${IPAddress}:${Port}:${safeHostname}"

            # Quote site name only if it contains spaces
            if ($SiteName -match '\s') {
                $siteArg = "/site.name:`"$SiteName`""
            } else {
                $siteArg = "/site.name:$SiteName"
            }

            # Build binding argument for appcmd
            $bindingArg = "/bindings.[protocol='https',bindingInformation='$bindingInfo'].sslFlags:$SslFlags"

            Write-Information "[VERBOSE] Running appcmd: $appcmd $siteArg $bindingArg"
            $appcmdOutput = & $appcmd set site $siteArg $bindingArg 2>&1
            Write-Information "[VERBOSE] appcmd output: $appcmdOutput"
        
            #& $appcmd set site $siteArg $bindingArg | Out-Null

            if ($LASTEXITCODE -ne 0) {
                Write-Warning "appcmd failed to set extended SslFlags ($SslFlags) for binding $bindingInfo."
            } else {
                Write-Information "[VERBOSE] Successfully updated SslFlags to $SslFlags via appcmd."
            }
        }

        return $addResult
    }
    catch {
        $errorMessage = "Unexpected error in New-KFIISSiteBinding: $($_.Exception.Message)"
        Write-Error $errorMessage
        return New-KeyfactorResult -Status Error -Code 999 -Step UnexpectedError -ErrorMessage $errorMessage
    }
}