function Get-KeyfactorIISBoundCertificates {

    $certificates = @()
    $totalBoundCertificates = 0

    try {
        Add-Type -Path "$env:windir\System32\inetsrv\Microsoft.Web.Administration.dll" -ErrorAction Stop
        $serverManager = [Microsoft.Web.Administration.ServerManager]::new()
    }
    catch {
        Write-Information `
            -Message "Failed to create the IIS ServerManager object. IIS may not be installed or the Microsoft.Web.Administration assembly could not be loaded.`n$($_.Exception.Message)" `
            -ErrorAction Stop
    }

    #
    # Verify IIS sites can actually be enumerated.
    #
    try {
        $websites = $serverManager.Sites

        if ($null -eq $websites) {
            Write-Information `
                -Message "Unable to enumerate IIS websites." `
                -ErrorAction Stop
        }

        if ($websites.Count -eq 0) {

            $siteCount = (Get-Service W3SVC -ErrorAction SilentlyContinue)

            if ($siteCount) {
                Write-Information @"
No IIS websites were returned.

Possible causes include:
  • The current user does not have permission to enumerate IIS configuration.
  • IIS contains no configured websites.
  • The IIS configuration is unavailable.
"@
            }

            return
        }
    }
    catch {
        Write-Error `
            -Message "Access denied while reading IIS configuration. Local Administrator privileges or an appropriately configured JEA endpoint are required.`n$($_.Exception.Message)" `
            -ErrorAction Stop
    }

    Write-Information "There were $($websites.Count) websites found."

    foreach ($site in $websites) {

        $siteName = $site.Name
        $siteBoundCertificateCount = 0

        foreach ($binding in $site.Bindings) {

            if ($binding.Protocol -eq 'https' -and $binding.CertificateHash) {

                $certHash = ($binding.CertificateHash | ForEach-Object { $_.ToString("X2") }) -join ""
                $storeName = if ($binding.CertificateStoreName) { $binding.CertificateStoreName } else { "My" }

                try {

                    $cert = Get-ChildItem "Cert:\LocalMachine\$storeName" |
                        Where-Object Thumbprint -eq $certHash

                    if (-not $cert) {
                        Write-Warning "Certificate with thumbprint '$certHash' was not found in Cert:\LocalMachine\$storeName."
                        continue
                    }

                    $certBase64 = [Convert]::ToBase64String($cert.RawData)
                    $ip, $port, $hostname = $binding.BindingInformation -split ":", 3

                    # Report the IP address exactly as it is stored in applicationHost.config
                    # (including blank, for legacy bindings) rather than normalizing it to '*'.
                    # Command should reflect the real, current binding configuration on the
                    # server. A separate normalized value is computed below purely to detect
                    # and dedupe pre-existing duplicate bindings (one stored blank, one stored
                    # as '*' for the same Port+Hostname) that may remain from servers upgraded
                    # before IIS/http.sys-equivalence matching existed in Add/Remove jobs.
                    $normalizedIp = ConvertTo-NormalizedBindingIP -IPAddress $ip

                    $certificates += [PSCustomObject]@{
                        SiteName          = $siteName
                        Binding           = $binding.BindingInformation
                        IPAddress         = $ip
                        NormalizedIP      = $normalizedIp
                        Port              = $port
                        Hostname          = $hostname
                        Protocol          = $binding.Protocol
                        SNI               = $binding.SslFlags
                        ProviderName      = Get-CertificateCSP $cert
                        SAN               = Get-CertificateSAN $cert
                        Certificate       = $cert.Subject
                        ExpiryDate        = $cert.NotAfter
                        Issuer            = $cert.Issuer
                        Thumbprint        = $cert.Thumbprint
                        HasPrivateKey     = $cert.HasPrivateKey
                        CertificateBase64 = $certBase64
                    }

                    $siteBoundCertificateCount++
                    $totalBoundCertificates++
                }
                catch {
                    Write-Warning "Could not retrieve certificate details for thumbprint '$certHash' in store '$storeName'."
                    Write-Warning $_
                }
            }
        }

        Write-Information "Website '$siteName' has $siteBoundCertificateCount HTTPS binding(s) with certificates."
    }

    Write-Information "A total of $totalBoundCertificates HTTPS binding(s) with valid certificates were found."

    if ($totalBoundCertificates -gt 0) {
        # Dedupe bindings that represent the same logical endpoint but were stored with
        # a blank IP vs '*' (pre-existing duplicates from servers upgraded before this
        # normalization fix existed). Group by the NormalizedIP (not the raw, as-reported
        # IPAddress) so a blank-IP binding and a '*' binding for the same Port+Hostname are
        # still recognized as duplicates and collapsed to one reported entry - but the
        # entry reported back to Command preserves whichever raw IP value is actually
        # configured, instead of always forcing '*'.
        $deduped = $certificates |
            Group-Object -Property SiteName, NormalizedIP, Port, Hostname, Protocol, Thumbprint |
            ForEach-Object {
                # Prefer an entry that is actually stored with a blank IP, so the real,
                # current legacy configuration is reflected back to Command rather than a
                # synthesized '*'. Otherwise take the first entry in the group.
                $preferred = $_.Group | Where-Object { [string]::IsNullOrWhiteSpace($_.IPAddress) } | Select-Object -First 1
                if (-not $preferred) {
                    $preferred = $_.Group | Select-Object -First 1
                }
                $preferred.Binding = "$($preferred.IPAddress):$($preferred.Port):$($preferred.Hostname)"
                $preferred.PSObject.Properties.Remove('NormalizedIP')
                $preferred
            }

        $deduped | ConvertTo-Json
    }
    else {
        Write-Information "No HTTPS bindings with valid certificates were found."
    }
}