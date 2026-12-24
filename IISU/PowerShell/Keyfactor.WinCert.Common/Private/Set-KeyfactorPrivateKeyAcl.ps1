# Codes reserved for private key ACL application (Set-KeyfactorPrivateKeyAcl)
# 600  Skipped  No PrivateKeyPermission SDDL was configured
# 601  Error    The configured SDDL could not be parsed (invalid syntax)
# 602  Error    Certificate could not be found in the specified store
# 603  Skipped  Certificate does not have a private key
# 604  Error    Unable to determine the private key container name
# 605  Error    Private key container file could not be located on disk
# 606  Error    Unexpected error while locating the private key container
# 607  Error    Failed to apply the SDDL to the private key (e.g. unresolvable account/SID)
# 608  Error    Unexpected/unhandled error

function Set-KeyfactorPrivateKeyAcl {
	<#
	.SYNOPSIS
		Applies a customer-supplied SDDL string to the private key container of a
		certificate's private key (CNG or legacy CSP).

	.DESCRIPTION
		This is a best-effort, non-fatal operation relative to the certificate
		deployment that invokes it. Any failure (invalid SDDL syntax, unresolvable
		account/SID, missing key file, etc.) is returned as a New-KeyfactorResult
		object with Status 'Error' or 'Skipped' so the caller can surface a
		Warning without failing the overall Add/Renew/Reenrollment job.
	#>
	param (
		[Parameter(Mandatory = $true)]
		[string]$Thumbprint,

		[Parameter(Mandatory = $true)]
		[string]$StoreName,

		[Parameter(Mandatory = $false)]
		[string]$Sddl
	)

	if ([string]::IsNullOrWhiteSpace($Sddl)) {
		return New-KeyfactorResult `
			-Status Skipped `
			-Code 600 `
			-Step PrivateKeyAcl `
			-Message "No PrivateKeyPermission SDDL was configured; skipping private key ACL application." `
			-Details @{ Thumbprint = $Thumbprint }
	}

	try {
		# ---------------------------------------------------------------------
		# Step: ValidateSddl
		#
		# Parse-only validation. This catches malformed SDDL syntax before any
		# attempt is made to touch the private key file on disk.
		# ---------------------------------------------------------------------
		try {
			[void](New-Object System.Security.AccessControl.RawSecurityDescriptor($Sddl))
		}
		catch {
			$msg = "The configured PrivateKeyPermission SDDL is invalid and could not be parsed: $($_.Exception.Message)"
			Write-Warning $msg
			return New-KeyfactorResult `
				-Status Error `
				-Code 601 `
				-Step ValidateSddl `
				-ErrorMessage $msg `
				-Details @{ Thumbprint = $Thumbprint; Sddl = $Sddl }
		}

		# ---------------------------------------------------------------------
		# Step: LoadCertificate
		# ---------------------------------------------------------------------
		$certPath = "Cert:\LocalMachine\$StoreName\$Thumbprint"
		$cert = Get-Item -Path $certPath -ErrorAction SilentlyContinue

		if (-not $cert) {
			$msg = "Certificate with thumbprint '$Thumbprint' was not found in store '$StoreName'; unable to apply private key permissions."
			Write-Warning $msg
			return New-KeyfactorResult `
				-Status Error `
				-Code 602 `
				-Step LoadCertificate `
				-ErrorMessage $msg `
				-Details @{ Thumbprint = $Thumbprint; StoreName = $StoreName }
		}

		if (-not $cert.HasPrivateKey) {
			$msg = "Certificate with thumbprint '$Thumbprint' does not have a private key; nothing to secure."
			Write-Warning $msg
			return New-KeyfactorResult `
				-Status Skipped `
				-Code 603 `
				-Step LoadCertificate `
				-Message $msg `
				-Details @{ Thumbprint = $Thumbprint }
		}

		# ---------------------------------------------------------------------
		# Step: LocateKeyFile
		#
		# Determine the on-disk private key container file for either a CNG
		# (modern) key or a legacy CSP key, then locate it under the well-known
		# ProgramData key storage folders.
		# ---------------------------------------------------------------------
		$keyFilePath = $null

		try {
			$uniqueKeyName = $null

			$rsaKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
			$dsaKey = $null
			if (-not $rsaKey) {
				$dsaKey = [System.Security.Cryptography.X509Certificates.ECDsaCertificateExtensions]::GetECDsaPrivateKey($cert)
			}

			if ($rsaKey -and ($rsaKey -is [System.Security.Cryptography.RSACng])) {
				$uniqueKeyName = $rsaKey.Key.UniqueName
			}
			elseif ($dsaKey -and ($dsaKey -is [System.Security.Cryptography.ECDsaCng])) {
				$uniqueKeyName = $dsaKey.Key.UniqueName
			}
			elseif ($rsaKey -and ($rsaKey -is [System.Security.Cryptography.RSACryptoServiceProvider])) {
				$uniqueKeyName = $rsaKey.CspKeyContainerInfo.UniqueKeyContainerName
			}
			elseif ($cert.PrivateKey -and $cert.PrivateKey.CspKeyContainerInfo) {
				$uniqueKeyName = $cert.PrivateKey.CspKeyContainerInfo.UniqueKeyContainerName
			}

			if ([string]::IsNullOrWhiteSpace($uniqueKeyName)) {
				$msg = "Unable to determine the private key container name for thumbprint '$Thumbprint'."
				Write-Warning $msg
				return New-KeyfactorResult `
					-Status Error `
					-Code 604 `
					-Step LocateKeyFile `
					-ErrorMessage $msg `
					-Details @{ Thumbprint = $Thumbprint }
			}

			$searchRoots = @(
				(Join-Path $env:ProgramData 'Microsoft\Crypto\Keys'),
				(Join-Path $env:ProgramData 'Microsoft\Crypto\RSA\MachineKeys'),
				(Join-Path $env:ProgramData 'Microsoft\Crypto\DSS\MachineKeys'),
				(Join-Path $env:ProgramData 'Microsoft\Crypto\ECC\MachineKeys')
			)

			foreach ($root in $searchRoots) {
				if (Test-Path $root) {
					$candidate = Join-Path $root $uniqueKeyName
					if (Test-Path $candidate) {
						$keyFilePath = $candidate
						break
					}
				}
			}

			if (-not $keyFilePath) {
				$msg = "Private key container file '$uniqueKeyName' for thumbprint '$Thumbprint' could not be located on disk."
				Write-Warning $msg
				return New-KeyfactorResult `
					-Status Error `
					-Code 605 `
					-Step LocateKeyFile `
					-ErrorMessage $msg `
					-Details @{ Thumbprint = $Thumbprint; KeyContainerName = $uniqueKeyName }
			}
		}
		catch {
			$msg = "Error while attempting to locate the private key container for thumbprint '$Thumbprint': $($_.Exception.Message)"
			Write-Warning $msg
			return New-KeyfactorResult `
				-Status Error `
				-Code 606 `
				-Step LocateKeyFile `
				-ErrorMessage $msg `
				-Details @{ Thumbprint = $Thumbprint }
		}

		# ---------------------------------------------------------------------
		# Step: ApplyAcl
		#
		# Apply the customer-supplied SDDL as the definitive security
		# descriptor for the private key file. A failure here (for example,
		# the SDDL references an account/SID that cannot be resolved on this
		# server) is reported but does not throw, allowing the caller to treat
		# the certificate deployment itself as successful while separately
		# reporting the ACL failure.
		# ---------------------------------------------------------------------
		try {
			$acl = New-Object System.Security.AccessControl.FileSecurity
			$acl.SetSecurityDescriptorSddlForm($Sddl)

			Set-Acl -Path $keyFilePath -AclObject $acl

			Write-Information "[VERBOSE] Applied PrivateKeyPermission SDDL to key file '$keyFilePath' for thumbprint '$Thumbprint'."

			return New-KeyfactorResult `
				-Status Success `
				-Code 0 `
				-Step ApplyAcl `
				-Message "Private key permissions applied successfully." `
				-Details @{ Thumbprint = $Thumbprint; KeyFilePath = $keyFilePath }
		}
		catch {
			$msg = "Failed to apply the configured PrivateKeyPermission SDDL to the private key for thumbprint '$Thumbprint'. This may indicate the SDDL references an account or SID that cannot be resolved on this server, or that the SDDL is not valid for a file security descriptor. Error: $($_.Exception.Message)"
			Write-Warning $msg
			return New-KeyfactorResult `
				-Status Error `
				-Code 607 `
				-Step ApplyAcl `
				-ErrorMessage $msg `
				-Details @{ Thumbprint = $Thumbprint; KeyFilePath = $keyFilePath }
		}
	}
	catch {
		$msg = "Unexpected error while applying private key permissions for thumbprint '$Thumbprint': $($_.Exception.Message)"
		Write-Warning $msg
		return New-KeyfactorResult `
			-Status Error `
			-Code 608 `
			-Step CatchAll `
			-ErrorMessage $msg `
			-Details @{ Thumbprint = $Thumbprint }
	}
}
