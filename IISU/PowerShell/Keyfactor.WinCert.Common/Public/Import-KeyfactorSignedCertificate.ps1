function Import-KeyfactorSignedCertificate {
    param (
        [Parameter(Mandatory = $true)]
        [byte[]]$RawData,               # RawData from the certificate

        [Parameter(Mandatory = $true)]
        [string]$StoreName,             # Store to which the certificate should be imported

        [Parameter(Mandatory = $false)]
        [string]$PrivateKeyPermission   # Optional SDDL to apply to the newly created private key
    )

    try {
        # Step 1: Convert raw certificate data to Base64 string with line breaks
        Write-Verbose "Converting raw certificate data to Base64 string."
        $csrData = [System.Convert]::ToBase64String($RawData, [System.Base64FormattingOptions]::InsertLineBreaks)

        # Step 2: Create PEM-formatted certificate content
        Write-Verbose "Creating PEM-formatted certificate content."
        $certContent = @(
            "-----BEGIN CERTIFICATE-----"
            $csrData
            "-----END CERTIFICATE-----"
        ) -join "`n"

        # Step 3: Create a temporary file for the certificate
        Write-Verbose "Creating a temporary file for the certificate."
        $cerFilename = [System.IO.Path]::GetTempFileName()
        Set-Content -Path $cerFilename -Value $certContent -Force
        Write-Verbose "Temporary certificate file created at: $cerFilename"

        # Step 4: Import the certificate into the specified store
        Write-Verbose "Importing the certificate to the store: Cert:\LocalMachine\$StoreName"
        Set-Location -Path "Cert:\LocalMachine\$StoreName"

        $importResult = Import-Certificate -FilePath $cerFilename
        if ($importResult) {
            Write-Verbose "Certificate successfully imported to Cert:\LocalMachine\$StoreName."
        } else {
            throw "Certificate import failed."
        }

        # Step 5: Cleanup temporary file
        if (Test-Path $cerFilename) {
            Remove-Item -Path $cerFilename -Force
            Write-Verbose "Temporary file deleted: $cerFilename"
        }

        # Step 6: Apply the configured private key permissions (best effort).
        # A failure here is logged as a warning but does not fail the
        # certificate import/re-enrollment itself. The warning text (if any)
        # is emitted as a second pipeline object so the calling C# code can
        # surface it as a job Warning without failing the re-enrollment.
        $aclResult = Set-KeyfactorPrivateKeyAcl -Thumbprint $importResult.Thumbprint -StoreName $StoreName -Sddl $PrivateKeyPermission
        $aclWarningMessage = $null
        if ($aclResult -and $aclResult.Status -eq 'Error') {
            $aclWarningMessage = "Private key permissions were not applied for thumbprint '$($importResult.Thumbprint)': $($aclResult.ErrorMessage)"
            Write-Warning $aclWarningMessage
        }

        # Step 7: Return the imported certificate's thumbprint, followed by an
        # optional ACL warning message as a second pipeline object.
        Write-Output $importResult.Thumbprint
        if ($aclWarningMessage) {
            Write-Output $aclWarningMessage
        }
        return

    } catch {
        Write-Error "An error occurred during the certificate export and import process: $_"
    }
}