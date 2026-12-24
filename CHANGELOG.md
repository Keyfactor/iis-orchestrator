4.3.0

* Added the optional **Private Key Permission (SDDL)** entry parameter (`PrivateKeyPermission`) to the WinCert and IISU store types. When supplied, a Security Descriptor Definition Language (SDDL) string is applied directly to the private key file created during an Add or Reenrollment job, allowing customers to customize which accounts/groups can access the private key. Applying the SDDL is a best-effort, non-fatal step: if the SDDL is malformed or references an account/SID that cannot be resolved on the target server, the certificate deployment still completes but the job reports a Warning (rather than a Failure) describing why the permissions were not applied.
* Fixed legacy IIS bindings with a blank IP address being silently converged onto `*` (All Unassigned) during certificate renewal/management jobs. Some customer requested that some existing bindings must remain on a blank IP (their Store Type default cannot be changed away from blank). `New-KeyfactorIISSiteBinding.ps1` now detects, before replacing a binding, whether an existing binding for the same Port/Host/Protocol already has a blank stored IP; if so, and the job is using the default `*` IP (i.e. no explicit IP override was requested), the replacement binding preserves the blank IP instead of converting it to `*`. 
* Fixed several related bugs that surfaced while testing a blank IP end-to-end: a `NullReferenceException` ("Object reference not set to an instance of an object") thrown while parsing the `IPAddress` entry parameter in `JobConfigurationParser.cs`, `IISManager.cs`, and `IISBindingInfo.cs` when Command sends a `null` value for an empty IP Address field; and a PowerShell parameter-binding error ("Cannot bind argument to parameter 'IPAddress' because it is an empty string") caused by `Add-IISBindingWithSSL.ps1`'s `$IPAddress` parameter being `Mandatory` without `[AllowEmptyString()]`. 
* The blank/`*` normalization logic used by inventory, removal, and the new preserve-on-renewal check has also been consolidated into a single shared helper (`ConvertTo-NormalizedBindingIP`) to keep behavior consistent across all three scripts going forward, and inventory now reports a binding's IP address exactly as stored (blank stays blank) instead of always normalizing it to `*` for Command. See the README for details on how blank-IP bindings are now handled.

4.2.0

* Added the option to mark private keys as exportable
* Fixed duplicate IIS bindings created when a legacy binding stored with a blank IP address is managed by this extension, which always defaults new/replacement bindings to `*` (All Unassigned). IIS/http.sys treat a blank IP and `*` as equivalent, but `Remove-KeyfactorIISSiteBinding.ps1` was matching on an exact `bindingInformation` string, so a stored `:443:` binding did not match a replacement search of `*:443:` and was never removed, leaving both bindings in place. Binding removal now parses the IP/Port/Host segments and treats a blank IP and `*` as equivalent when matching, while still requiring an exact Port, Host, and Protocol match; the replacement binding continues to be created with the IP supplied by the job (`*` by default), converging legacy blank-IP bindings onto `*` over time. `Get-KeyfactorIISBoundCertificates.ps1` (inventory) was also updated to normalize a blank IP to `*` and dedupe bindings that already exist in both forms on a server (from before this fix), so pre-existing duplicates are reported back to Command as a single binding instead of two.


4.1.0

* Added WinNetSH store type for managing SSL certificates bound to HTTP.sys via `netsh http sslcert` (e.g. the WinRM HTTPS listener, or any other HTTP.sys-hosted service without its own certificate-binding mechanism). Supports Inventory, Add, Remove, and Reenrollment (ODKG), following the same binding-based pattern as WinIIS, including local-agent, remote WinRM/SSH, and JEA connections. Since `netsh` has no native PowerShell cmdlet, bindings are managed by shelling out to `netsh.exe` and parsing its text output. `netsh http add sslcert` requires an AppId; when the entry parameter is left blank, this store type reuses an existing binding's AppId across a renewal (rather than changing it) or generates a new one for a brand-new binding, and reports back whichever value was actually used.
* Added WinLDAP store type for managing the AD DS (Active Directory Domain Services) LDAPS server certificate on a Domain Controller - automates staging the certificate into the Personal store and registering it into the NTDS service certificate store that the LDAPS listener uses. Supports both local-agent and remote WinRM/JEA/SSH connections, following the same pattern as WinSQL. The NTDS service store is read from/written to/removed from directly via the registry (an `X509Certificate2` `SerializedCert` export, matching what Windows itself stores there) rather than via certutil.exe, since certutil's `-addstore`/`-delstore` verbs turned out not to support service-specific stores at all. Domain Controllers are Tier-0 assets - see docsource/winldap.md for DC-specific caveats (including an unverified question about JEA virtual-account registry permissions) to validate before relying on remote/JEA management in production.
* Added Reenrollment (On-Device Key Generation / ODKG) support for WinLDAP, matching WinCert/IISU/WinSql. The private key is generated locally on the Domain Controller via `certreq`; only the CSR is sent to Command. The signed certificate is staged into the Personal store and then registered into the NTDS service certificate store the same way a normal Add is, including the same LDAPS eligibility check.

4.0.0

* As of this version of the extension, SANs will be handled through the ODKG Enrollment page in Command and will no longer use the SAN Entry Parameter. This version, we are removing all support for the SAN Entry Parameter. If you are still using the SAN Entry Parameter, you will need to remove it from your store types and re-run inventory to remove it from your database.
* Adding JEA Support for local PowerShell execution.  This will allow for more secure execution of the extension when running in a local PowerShell Runspace.  To utilize this feature, you will need to create a JEA endpoint on the target server and specify the endpoint name as a new parameter in the specific Cert Store definition.  Refer to the README for more details.
* .NET6 assemblies are no longer supported.
* Fixed a problem when passing a bad CSP, the job was reporting successful, but did not actually add/bind the certificate.
* Enhanced Crypto Service Provider (CSP) discovery and validation to work correctly on localized Windows installations. Customers running Traditional Chinese Windows (zh-TW / CP950) reported that certificate add jobs were failing with "Crypto Service Provider ... is either invalid or not found on this system." even when the requested CSP was installed. The root cause was that `Get-CryptoProviders` parsed `certutil -csplist` output and matched on the literal English label "Provider Name:", which is translated on non en-US Windows, causing the enumerated provider list to come back empty and every CSP name to fail validation. Provider enumeration now reads from the culture-invariant registry hive `HKLM:\SOFTWARE\Microsoft\Cryptography\Defaults\Provider` (with a code-page-safe `certutil` fallback for hardened systems where the registry hive is unavailable), and CSP name matching in `Validate-CryptoProvider` now uses ordinal, case-insensitive comparison so results are unaffected by the current thread culture (Turkish-I folding, full-/half-width character folding, etc.).
* Since adding JEA, lower privileged users can now run the extension in a local PowerShell Runspace without needing to be a member of the Administrators group.  This is a security improvement, but it does require that the user has been granted access to the JEA endpoint on the target server.  When running IIS jobs without JEA endpoints, the credentials entered will still need Administrative permissions.  If you are running into permission issues, please check your JEA configuration and ensure that the user has been granted access to the endpoint.
* Fixed IIS Inventory error propagation across all connection types (Local, WinRM, JEA, SSH). Previously, when the cmdlet encountered errors (e.g., insufficient admin rights), it used Write-Warning/Write-Information which didn't signal failure to the orchestrator. Over remote sessions, PS.HadErrors remained false and jobs returned 0 certificates with no indication of failure, making it impossible to distinguish between "no certificates found" vs "access denied". The cmdlet now returns structured KeyfactorResult JSON objects for all error scenarios, which the orchestrator detects and reports in JobResult.FailureMessage. This ensures reliable error detection and reporting regardless of connection type (Local PowerShell, WinRM HTTP/HTTPS, JEA endpoints, SSH sessions).
* Fixed a potential issue where temporary files created during a remote ssh connection could be left behind if the job failed before cleanup. The cmdlet now uses a try/finally block to ensure that temporary files are deleted even if an error occurs during execution.

3.0.4
* Added an initialize script when creating an out of process PowerShell instance.  This is necessary due to a known bug in the PowerShell SDK that leaks environmental variables which then causes subsequent PowerShell instances to use the leaked values.
 
3.0.3
* Updated the PowerShell SDK to 7.4.17 to address a vulnerability in the System.Security.Cryptography.XML package.
Unreleased

* Added WinNetSH store type for managing SSL certificates bound to HTTP.sys via `netsh http sslcert` (e.g. the WinRM HTTPS listener, or any other HTTP.sys-hosted service without its own certificate-binding mechanism). Supports Inventory, Add, Remove, and Reenrollment (ODKG), following the same binding-based pattern as WinIIS, including local-agent, remote WinRM/SSH, and JEA connections. Since `netsh` has no native PowerShell cmdlet, bindings are managed by shelling out to `netsh.exe` and parsing its text output. `netsh http add sslcert` requires an AppId; when the entry parameter is left blank, this store type reuses an existing binding's AppId across a renewal (rather than changing it) or generates a new one for a brand-new binding, and reports back whichever value was actually used.
* Added WinLDAP store type for managing the AD DS (Active Directory Domain Services) LDAPS server certificate on a Domain Controller - automates staging the certificate into the Personal store and registering it into the NTDS service certificate store that the LDAPS listener uses. Supports both local-agent and remote WinRM/JEA/SSH connections, following the same pattern as WinSQL. The NTDS service store is read from/written to/removed from directly via the registry (an `X509Certificate2` `SerializedCert` export, matching what Windows itself stores there) rather than via certutil.exe, since certutil's `-addstore`/`-delstore` verbs turned out not to support service-specific stores at all. Domain Controllers are Tier-0 assets - see docsource/winldap.md for DC-specific caveats (including an unverified question about JEA virtual-account registry permissions) to validate before relying on remote/JEA management in production.
* Added Reenrollment (On-Device Key Generation / ODKG) support for WinLDAP, matching WinCert/IISU/WinSql. The private key is generated locally on the Domain Controller via `certreq`; only the CSR is sent to Command. The signed certificate is staged into the Personal store and then registered into the NTDS service certificate store the same way a normal Add is, including the same LDAPS eligibility check.
 
3.0.2

* Fixed SQL service restart behavior: previously the extension could stop multiple SQL services and fail to start all of them. It now restarts only the SQL service associated with the certificate being renewed.

3.0.1

* Fixed an issues when renewing ECC Certificates

3.0.0

* As of this version of the extension, SANs will be handled through the ODKG Enrollment page in Command, and will no longer use the SAN Entry Parameter. This version, we are removing the Entry Parameter "SAN" from the integration-manifest.json, but will still support previous versions of Command in the event the SAN Entry Parameter is passed. The next major version (4.0) will remove all support for the SAN Entry Parameter.
* Added WinADFS Store Type for rotating certificates in ADFS environments.  Please note, only the service-communications certificate is rotated throughout your farm.
* Internal only: Added Integration Tests to aid in future development and testing.
* Improved messaging in the event an Entry Parameter is missing (or does not meet the casing requirements)
* Fixed the SNI/SSL flag being returned during inventory, now returns extended SSL flags
* Fixed the SNI/SSL flag when binding the certificate to allow for extended SSL flags
* Added SSL Flag validation to make sure the bit flag is correct.  These are the valid bit flags for the version of Windows:

### Windows Server 2012 R2 / Windows 8.1 and earlier (IIS 8.5)

  * 0    No SNI
  * 1    Use SNI
  * 2    Use Centralized SSL certificate store.

### Windows Server 2016 (IIS 10.0)

  * 0    No SNI
  * 1    Use SNI
  * 4    Disable HTTP/2.

### Windows Server 2019 (IIS 10.0.17763)

  * 0    No SNI
  * 1    Use SNI
  * 4    Disable HTTP/2.
  * 8    Disable OCSP Stapling.

### Windows Server 2022+ (IIS 10.0.20348+)

  * 0    No SNI
  * 1    Use SNI
  * 4    Disable HTTP/2.
  * 8    Disable OCSP Stapling.
  * 16    Disable QUIC.
  * 32    Disable TLS 1.3 over TCP.
  * 64    Disable Legacy TLS.

2.6.4

* Fixed an issue with SSL Flags greater than 3 were not being applied correctly to newer IIS servers.
* Fixed an issue when formatting private RSA keys when connecting using the ssh protocol.
* When using ssh protocol in containers, the SQL ACL on private keys was not being updating correctly.  This has been fixed.
* Updated documentation to indicate that the username and password fields on the Cert Store are automatically added by Command.

2.6.3

* Fixed re-enrollment or ODKG job when RDN Components contained escaped commas.
* Updated renewal job for IIS Certs to delete the old cert if not bound or used by other web sites.
* Improved Inventory reporting of CSP when cert uses newer CNG Keys.
* Fixed an issue with complex PFX passwords that contained special characters such as '@' or '$', etc.
* Fixed an issue when adding certificate to store, sometimes the wrong thumbprint was returned, thus breaking web site binding.
* Removed the IIS bindings check.  Now bindings are handled similar to IIS - if you bind a cert to a site using the same bindings, you risk the possibility of one of the duplicate sites to stop working and the certificate being bound to either site.  Refer to IIS Documentation pertaining to HTTPS binding.
* Fixed an issue with (remote) ODKG jobs that caused an error when the CSP was not specified that included bindings.
* Fixed an issue with (remote) ODKG jobs that caused an error when the CSP was not specified that did not require binding.

2.6.2

* Fixed error when attempting to connect to remote computer using UO service account
* Fixed error when connecting to remote computer using HTTPS; was defaulting to HTTP
* Fixed the creation of a certificate when the Cryptographic Service Provider was changed by the user
* Updated logic when getting the CSP.  Now supports modern CHG and legacy CAPI APIs.  This will allow the CSP to show in the stores inventory.
* Re-factored code to eliminate warnings
* Bumped up he following packages to eliminate .net vulnerabilities and obsolete packages:
    * Keyfactor.Orchestrators.IOrchestratorJobExtensions" Version="1.0.0"
    * Microsoft.PowerShell.SDK" Version="7.4.10" Condition="'$(TargetFramework)' == 'net8.0'"
    * runtime.linux-arm64.runtime.native.System.IO.Ports" Version="9.0.5"
    * runtime.osx-arm64.runtime.native.System.IO.Ports" Version="9.0.5"
    * System.Formats.Asn1" Version="8.0.2" Condition="'$(TargetFramework)' == 'net6.0'"
    * System.Formats.Asn1" Version="9.0.0" Condition="'$(TargetFramework)' == 'net8.0'"
    * System.IO.Packaging" Version="6.0.2" Condition="'$(TargetFramework)' == 'net6.0'"
    * System.IO.Packaging" Version="8.0.1" Condition="'$(TargetFramework)' == 'net8.0'"
    * System.Text.Json" Version="8.0.5"

2.6.1

* Documentation updates for the 2.6 release
* Fix a naming typo in the 2.5 migration SQL script
* Update integration-manifest.json
* Updated the Alias in IIS to also include Site-Name.  NOTE: Inventory will need to be performed prior to any management job to include new Alias format.
* Added Bindings check when attempting to add bindings that already exist or are ambiguous.  NOTE:  If you wish to add multiple bindings with the same IP:Port, Hostname must be included and SNI flag must be set to a minimum of '1'. Failure to do this can result in failed jobs with a binding conflict error message.
* Bumped Keyfactor.Orchestrator.Common to 3.2.0 to correct signing issue.
* Bumped System.IO.Packaging to 6.0.2 & 8.0.1 for .Net vulnerabilities.

2.6.0

* Added the ability to run the extension in a Linux environment.  To utilize this change, for each Cert Store Types (WinCert/WinIIS/WinSQL), add ssh to the Custom Field <b>WinRM Protocol</b>.  When using ssh as a protocol, make sure to enter the appropriate ssh port number under WinRM Port.
* NOTE: For legacy purposes the Display names WinRM Protocol and WinRM Port are maintained although the type of protocols now includes ssh.
* Moved all inventory and management jobs to external PowerShell script file .\PowerShellScripts\WinCertScripts.ps1
* Changed how IIS Bound certificates are deleted; Certificates are only deleted from the certificate store when the certificate is NOT BOUND to any other sites.
* NOTE:  This version was not publicly released.

2.5.1

* Fixed WinSQL service name when InstanceID differs from InstanceName

2.5.0

* Added the Bindings to the end of the thumbprint to make the alias unique.
* Using new IISWebBindings cmdlet to use additional SSL flags when binding certificate to website.
* NOTE:  The property SNIFlag has changed from a multi-select to a string with default of "0". To properly use the new SNI/SSL flags you can delete the SNIFlag from the store type and re-add the field as described in the ReadMe. If you have several existing cert stores, you may can execute the SQL script (IISU Sni Flag 2.5 upgrade script) to update the field type.  Consult your Keyfactor Rep for help.
* Added multi-platform support for .Net6 and .Net8.
* Updated various PowerShell scripts to handle both .Net6 and .Net8 differences (specifically the absence of the WebAdministration module in PS SDK 7.4.x+)
* Fixed issue to update multiple websites when using the same cert.
* Removed renewal thumbprint logic to update multiple website; each job now updates its own specific certificate.

2.4.4

* Fix an issue with WinRM parameters when migrating Legacy IIS Stores to the WinCert type
* Fix an issue with "Delete" script in the Legacy IIS Migration that did not remove some records from dependent tables

2.4.3

* Adding Legacy IIS Migration scripting and ReadMe guide

2.4.2

* Correct false positive error when completing an IIS inventory job.
* Revert to specifying the version of PowerShell to use when establishing a local PowerShell Runspace.
* Fixed typo in error message.

2.4.1

* Modified the CertUtil logic to use the -addstore argument when no password is sent with the certificate information.
* Added additional error trapping and trace logs

2.4.0

* Changed the way certificates are added to cert stores.  CertUtil is now used to import the PFX certificate into the associated store.  The CSP is now considered when maintaining certificates, empty CSP values will result in using the machines default CSP.
* Added the Crypto Service Provider and SAN Entry Parameters to be used on Inventory queries, Adding and ReEnrollments for the WinCert, WinSQL and IISU extensions.
* Changed how Client Machine Names are handled when a 'localhost' connection is desired.  The new naming convention is:  {machineName}|localmachine.  This will eliminate the issue of unique naming conflicts.
* Updated the manifest.json to now include WinSQL ReEnrollment.
* Updated the integration-manifest.json file for new fields in cert store types.

2.3.2

* Changed the Open Cert Store access level from a '5' to 'MaxAllowed'

2.3.1

* Added additional error trapping for WinRM connections to allow actual error on failure.

2.3.0

* Added Sql Server Binding Support
* Modified WinCert Advanced PrivateKeyAllowed setting from Required to Optional
  
2.2.2

* Removed empty constructor to resolve PAM provider error when using WinCert store types

2.2.1

* Fixed issue where https binding without cert was causing an error
  
2.2.0

* Added Support for GMSA Account by using no value for ServerUsernanme and ServerPassword. KF Command version 10.2 or later is required to specify empty credentials.

* Added local PowerShell support, triggered when specifying 'localhost' as the client machine while using the IISU or WinCert Orchestrator.  This change was tested using KF Command 10.3
* Moved to .NET 6

2.1.1

* Fixed the missing site name error when issuing a WinCert job when writing trace log settings to the log file.
* Several display names changed in the documented certificate store type definitions. There are no changes to the internal type or parameter names, so no migration is necessary for currently configured stores.
    * Display name for IISU changed to "IIS Bound Certificate".
    * Display name for WinCert changed to "Windows Certificate".
    * Display names for several Store and Entry parameters changed to be more descriptive and UI friendly.
* Significant ReadMe cleanup

2.1.0

* Fixed issue that was occurring during renewal when there were bindings outside of http and https like net.tcp
* Added PAM registration/initialization documentation in README.md
* Resolved Null HostName error
* Added WinCert Cert Store Type
* Added custom property parser to not show any passwords
* Removed any password references in trace logs and output settings in JSON format

2.0.0

* Add support for re-enrollment jobs (On Device Key Generation) with the ability to specify a cryptographic provider. Specification of cryptographic provider allows HSM (Hardware Security Module) use.
* Local PAM Support added (requires Universal Orchestrator Framework version 10.1)
* Certificate store type changed from IISBin to IISU. See README for migration notes.

1.1.3

* Made WinRM port a store parameter
* Made WinRM protocol a store parameter
* IISWBin 1.1.3 upgrade script.sql added to upgrade from 1.1.2

1.1.0

* Migrate to Universal Orchestrator (KF9 / .NET Core)
* Perform Renewals using RenewalThumbprint

1.0.3

* Add support for the SNI Flags when creating new bindings.  Supported flags include:
    * 0  No SNI
    * 1  SNI Enabled
    * 2  Non SNI binding which uses Central Certificate Store
    * 3  SNI binding which uses Central Certificate Store
* Last release to support Windows Orchestrator (KF8)

1.0.2

* Remove dependence on Windows.Web.Administration on the orchestrator server.  The agent will now use the local version on the managed server via remote PowerShell
* add support for the IncludePortInSPN flag
* add support to use credentials from Keyfactor for Add/Remove/Inventory jobs.  
