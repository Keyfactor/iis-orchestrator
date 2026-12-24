// Copyright 2022 Keyfactor
// 
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// 
//     http://www.apache.org/licenses/LICENSE-2.0
// 
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// Ignore Spelling: Keyfactor Reenrollment

// 021225 rcp   Cleaned up and removed unnecessary code

using Keyfactor.Logging;
using Keyfactor.Orchestrators.Common.Enums;
using Keyfactor.Orchestrators.Extensions;
using Newtonsoft.Json;
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Management.Automation;
using System.Security.Cryptography.X509Certificates;
using Microsoft.Extensions.Logging;
using Keyfactor.Orchestrators.Extensions.Interfaces;
using System.Linq;
using Keyfactor.Extensions.Orchestrator.WindowsCertStore.IISU;
using Keyfactor.Extensions.Orchestrator.WindowsCertStore.WinSql;
using Keyfactor.Extensions.Orchestrator.WindowsCertStore.WinLdap;
using Keyfactor.Extensions.Orchestrator.WindowsCertStore.WinNetSH;
using Keyfactor.Extensions.Orchestrator.WindowsCertStore.Models;
using System.Numerics;

namespace Keyfactor.Extensions.Orchestrator.WindowsCertStore
{
    public class ClientPSCertStoreReEnrollment
    {
        private readonly ILogger _logger;
        private readonly IPAMSecretResolver _resolver;

        private PSHelper _psHelper;
#pragma warning disable CS8632 // The annotation for nullable reference types should only be used in code within a '#nullable' annotations context.
        private Collection<PSObject>? _results;
        private string? _privateKeyAclWarning;
#pragma warning restore CS8632 // The annotation for nullable reference types should only be used in code within a '#nullable' annotations context.

        // Empty constructor for testing purposes
        public ClientPSCertStoreReEnrollment()
        {
            _logger = LogHandler.GetClassLogger(typeof(ClientPSCertStoreReEnrollment));
        }

        public ClientPSCertStoreReEnrollment(ILogger logger, IPAMSecretResolver resolver)
        {
            _logger = logger;
            _resolver = resolver;
        }

        public JobResult PerformReEnrollment(ReenrollmentJobConfiguration config, SubmitReenrollmentCSR submitReenrollment, CertStoreBindingTypeENUM bindingType)
        {
            JobResult jobResult = null;

            try
            {
                _logger.MethodEntry();

                var serverUserName = PAMUtilities.ResolvePAMField(_resolver, _logger, "Server UserName", config.ServerUsername);
                var serverPassword = PAMUtilities.ResolvePAMField(_resolver, _logger, "Server Password", config.ServerPassword);

                // Get JobProperties from Config
                var subjectText = config.JobProperties["subjectText"] as string;
                var providerName = config.JobProperties["ProviderName"] as string;
                var keyType = config.JobProperties["keyType"] as string;

                string privateKeyPermission = null;
                if (config.JobProperties.TryGetValue("PrivateKeyPermission", out var rawPrivateKeyPermission) && rawPrivateKeyPermission is not null)
                {
                    privateKeyPermission = rawPrivateKeyPermission.ToString();
                }

                // Prior to Version 3.0, SANs were passed using config.JobProperties.
                // Now they are passed as a config parameter, but we will check both to maintain backward compatibility.
                // Version 3.0 and greater will default to the new SANs parameter.
                var SAN = ResolveSANString(config);

                int keySize = 0;
                if (config.JobProperties["keySize"] is not null && int.TryParse(config.JobProperties["keySize"].ToString(), out int size))
                {
                    keySize = size;
                }

                // Extract values necessary to create remote PS connection
                JobProperties jobProperties = JsonConvert.DeserializeObject<JobProperties>(config.CertificateStoreDetails.Properties,
                    new JsonSerializerSettings { DefaultValueHandling = DefaultValueHandling.Populate });

                string protocol = jobProperties.WinRmProtocol;
                string port = jobProperties.WinRmPort;
                bool includePortInSPN = jobProperties.SpnPortFlag;
                string jeaEndpoint = jobProperties?.JEAEndpointName ?? "";
                string clientMachineName = config.CertificateStoreDetails.ClientMachine;
                string storePath = config.CertificateStoreDetails.StorePath;

                _psHelper = new(protocol, port, includePortInSPN, clientMachineName, serverUserName, serverPassword, jeaEndpoint: jeaEndpoint, adminPrivilegesRequired: bindingType == CertStoreBindingTypeENUM.WinIIS || bindingType == CertStoreBindingTypeENUM.WinNetSH);
                _psHelper.Initialize();

                using (_psHelper)
                {
                    // First create and return the CSR
                    _logger.LogTrace($"Subject Text: {subjectText}");
                    _logger.LogTrace($"Provider Name: {providerName}");
                    _logger.LogTrace($"Key Type: {keyType}");
                    _logger.LogTrace($"Key Size: {keySize}");
                    _logger.LogTrace($"SAN: {SAN}");

                    string csr = string.Empty;

                    try
                    {
                        _logger.LogTrace("Attempting to Create CSR");
                        csr = CreateCSR(subjectText, providerName, keyType, keySize, SAN);
                        _logger.LogTrace("Returned from creating CSR");
                    }
                    catch (Exception ex)
                    {
                        _logger.LogError($"Error while attempting to create the CSR: {ex.Message}");
                        throw new Exception($"Unable to create the CSR file.  {ex.Message}");
                    }

                    _logger.LogTrace($"CSR Contents: '{csr}'");

                    if (csr != string.Empty)
                    {
                        // Submit and Sign the CSR in Command
                        _logger.LogTrace("Attempting to sign CSR");
                        X509Certificate2 myCert = submitReenrollment.Invoke(csr);

                        if (myCert == null) { throw new Exception("Command was unable to sign the CSR."); }

                        // Import the certificate. WinLDAP's storePath ("NTDS\My") is not a real
                        // Cert: provider path - Import-KeyfactorSignedCertificate expects one, so
                        // WinLDAP always imports into the Personal ("My") store first, matching
                        // Add-KeyfactorLdapsCertificate's own staging step. The WinLdap case below
                        // then registers that same certificate into the NTDS service store.
                        string importStoreName = bindingType == CertStoreBindingTypeENUM.WinLdap ? "My" : storePath;
                        string thumbprint = ImportCertificate(myCert.RawData, importStoreName, privateKeyPermission);

                        // If there is binding, bind it to the correct store type
                        if (thumbprint != null)
                        {
                            switch (bindingType)
                            {
                                case CertStoreBindingTypeENUM.WinIIS:
                                    OrchestratorJobStatusJobResult psResult = OrchestratorJobStatusJobResult.Unknown;
                                    string failureMessage = "";

                                    // Bind Certificate to IIS Site
                                    IISBindingInfo bindingInfo = new IISBindingInfo(config.JobProperties);
                                    var results = WinIISBinding.BindCertificate(_psHelper, bindingInfo, thumbprint, "", storePath);
                                    if (results != null && results.Count > 0)
                                    {
                                        if (results[0] != null && results[0].Properties["Status"] != null)
                                        {
                                            string status = results[0].Properties["Status"]?.Value as string ?? string.Empty;
                                            int code = results[0].Properties["Code"]?.Value is int iCode ? iCode : -1;
                                            string step = results[0].Properties["Step"]?.Value as string ?? string.Empty;
                                            string message = results[0].Properties["Message"]?.Value as string ?? string.Empty;
                                            string errorMessage = results[0].Properties["ErrorMessage"]?.Value as string ?? string.Empty;

                                            switch (status)
                                            {
                                                case "Success":
                                                    psResult = OrchestratorJobStatusJobResult.Success;
                                                    _logger.LogDebug($"PowerShell function New-KeyfactorIISSiteBinding returned successfully with Code: {code}, on Step: {step}");
                                                    break;
                                                case "Skipped":
                                                    psResult = OrchestratorJobStatusJobResult.Failure;
                                                    failureMessage = ($"PowerShell function New-KeyfactorIISSiteBinding failed on step: {step} - message:\n {errorMessage}");
                                                    _logger.LogDebug(failureMessage);
                                                    break;
                                                case "Warning":
                                                    psResult = OrchestratorJobStatusJobResult.Warning;
                                                    _logger.LogDebug($"PowerShell function New-KeyfactorIISSiteBinding returned with a Warning on step: {step} with code: {code} - message: {message}");
                                                    break;
                                                case "Error":
                                                    psResult = OrchestratorJobStatusJobResult.Failure;
                                                    failureMessage = ($"PowerShell function New-KeyfactorIISSiteBinding failed on step: {step} with code: {code} - message: {errorMessage}");
                                                    _logger.LogDebug(failureMessage);
                                                    break;
                                                default:
                                                    psResult = OrchestratorJobStatusJobResult.Unknown;
                                                    _logger.LogWarning("Unknown status returned from New-KeyfactorIISSiteBinding: " + status);
                                                    break;
                                            }
                                        }
                                        else
                                        {
                                            _logger.LogWarning("Unexpected object returned from PowerShell.");
                                            psResult = OrchestratorJobStatusJobResult.Unknown;
                                        }
                                    }
                                    else
                                    {
                                        _logger.LogWarning("PowerShell script returned with no results.");
                                        psResult = OrchestratorJobStatusJobResult.Unknown;
                                    }

                                    jobResult = new JobResult
                                    {
                                        Result = psResult,
                                        JobHistoryId = config.JobHistoryId,
                                        FailureMessage = failureMessage
                                    };
                                    break;

                                case CertStoreBindingTypeENUM.WinSQL:
                                    // Bind Certificate to SQL Instance
                                    string sqlInstanceNames = "MSSQLSERVER";
                                    if (config.JobProperties.ContainsKey("InstanceName"))
                                    {
                                        sqlInstanceNames = config.JobProperties["InstanceName"]?.ToString() ?? "MSSQLSERVER";
                                    }
                                    WinSqlBinding.BindSQLCertificate(_psHelper, sqlInstanceNames, thumbprint, "", storePath, false);

                                    jobResult = new JobResult
                                    {
                                        Result = OrchestratorJobStatusJobResult.Success,
                                        JobHistoryId = config.JobHistoryId,
                                        FailureMessage = ""
                                    };

                                    break;

                                case CertStoreBindingTypeENUM.None:

                                    jobResult = new JobResult
                                    {
                                        Result = OrchestratorJobStatusJobResult.Success,
                                        JobHistoryId = config.JobHistoryId,
                                        FailureMessage = ""
                                    };

                                    break;

                                case CertStoreBindingTypeENUM.WinLdap:
                                    // Certificate is already in Cert:\LocalMachine\My at this point
                                    // (see importStoreName above) - register it into the NTDS
                                    // service store (storePath, e.g. "NTDS\My"), the same
                                    // eligibility-checked write Add-KeyfactorLdapsCertificate does.
                                    ResultObject registerResult = WinLdapBinding.RegisterCertificate(_psHelper, thumbprint, storePath);

                                    if (!registerResult.IsSuccess)
                                    {
                                        string detail = !string.IsNullOrEmpty(registerResult.ErrorMessage)
                                            ? registerResult.ErrorMessage
                                            : registerResult.Message;

                                        jobResult = new JobResult
                                        {
                                            Result = OrchestratorJobStatusJobResult.Failure,
                                            JobHistoryId = config.JobHistoryId,
                                            FailureMessage = $"Registering the re-enrolled certificate into the NTDS service store '{storePath}' failed at step '{registerResult.Step}' (code {registerResult.Code}): {detail}"
                                        };
                                    }
                                    else
                                    {
                                        jobResult = new JobResult
                                        {
                                            Result = OrchestratorJobStatusJobResult.Success,
                                            JobHistoryId = config.JobHistoryId,
                                            FailureMessage = ""
                                        };
                                    }

                                    break;

                                case CertStoreBindingTypeENUM.WinNetSH:
                                    // Certificate is already in Cert:\LocalMachine\<storePath> at this
                                    // point (storePath is a real Cert: path for WinNetSH, unlike
                                    // WinLdap's "NTDS\My") - bind it to the netsh http sslcert entry
                                    // described by this store's entry parameters (IPAddress/Port/
                                    // HostName/AppId), the same rebind logic Management.cs's Add uses.
                                    NetSHBindingInfo netshBindingInfo = new NetSHBindingInfo(config.JobProperties);
                                    ResultObject netshBindResult = WinNetSHBinding.BindCertificate(_psHelper, netshBindingInfo, thumbprint, storePath);

                                    if (!netshBindResult.IsSuccess)
                                    {
                                        string detail = !string.IsNullOrEmpty(netshBindResult.ErrorMessage)
                                            ? netshBindResult.ErrorMessage
                                            : netshBindResult.Message;

                                        jobResult = new JobResult
                                        {
                                            Result = OrchestratorJobStatusJobResult.Failure,
                                            JobHistoryId = config.JobHistoryId,
                                            FailureMessage = $"Binding the re-enrolled certificate to {netshBindingInfo.IPAddress}:{netshBindingInfo.Port} failed at step '{netshBindResult.Step}' (code {netshBindResult.Code}): {detail}"
                                        };
                                    }
                                    else
                                    {
                                        string netshMessage = "";
                                        if (netshBindResult.Details != null &&
                                            netshBindResult.Details.TryGetValue("AppId", out var resolvedAppId) &&
                                            netshBindResult.Details.TryGetValue("AppIdSource", out var appIdSource) &&
                                            !string.Equals(appIdSource?.ToString(), "Supplied", StringComparison.OrdinalIgnoreCase))
                                        {
                                            netshMessage = $"Certificate bound successfully. AppId was {appIdSource?.ToString()?.ToLowerInvariant()} for this binding: {resolvedAppId}";
                                        }

                                        jobResult = new JobResult
                                        {
                                            Result = OrchestratorJobStatusJobResult.Success,
                                            JobHistoryId = config.JobHistoryId,
                                            FailureMessage = netshMessage
                                        };
                                    }

                                    break;
                            }
                        }
                        else
                        {
                            jobResult = new JobResult
                            {
                                Result = OrchestratorJobStatusJobResult.Failure,
                                JobHistoryId = config.JobHistoryId,
                                FailureMessage = "There was no thumbprint to bind."
                            };
                        }
                    }
                    else
                    {
                        jobResult = new JobResult
                        {
                            Result = OrchestratorJobStatusJobResult.Failure,
                            JobHistoryId = config.JobHistoryId,
                            FailureMessage = "No CSR was generated to perform a reenrollment.  Please check the logs for further details."
                        };

                    }
                }

                if (jobResult != null && jobResult.Result == OrchestratorJobStatusJobResult.Success && !string.IsNullOrEmpty(_privateKeyAclWarning))
                {
                    jobResult = new JobResult
                    {
                        Result = OrchestratorJobStatusJobResult.Warning,
                        JobHistoryId = jobResult.JobHistoryId,
                        FailureMessage = _privateKeyAclWarning
                    };
                }

                return jobResult;

            }
            catch (Exception ex)
            {
                return new JobResult
                {
                    Result = OrchestratorJobStatusJobResult.Failure,
                    JobHistoryId = config.JobHistoryId,
                    FailureMessage = ex.Message
                };
            }
            finally
            {
                if (_psHelper != null)
                {
                    _psHelper.Terminate();
                }
            }
        }

        private string CreateCSR(string subjectText, string providerName, string keyType, int keySize, string SAN)
        {
            string errorMsg = "";

            try
            {
                string myCSR = "";

                _logger.LogTrace("Entering ReEnrollment function: CreateCSR");

                // Set the parameters for the function
                var parameters = new Dictionary<string, object>
                {
                    { "subjectText", subjectText },
                    { "providerName", providerName },
                    { "keyType", keyType },
                    { "keyLength", keySize },
                    { "SAN", SAN }
                };
                _logger.LogInformation("Attempting to execute PS function (New-KeyfactorODKGEnrollment)");
                _results = _psHelper.ExecutePowerShell("New-KeyfactorODKGEnrollment", parameters);
                _logger.LogInformation("Returned from executing PS function (New-KeyfactorODKGEnrollment)");

                // This should return the CSR that was generated
                if (_results == null || _results.Count == 0)
                {
                    _logger.LogError("No results were returned, resulting in no CSR created.");
                }
                else if (_results.Count == 1)
                {
                    myCSR = _results[0]?.ToString();
                    if (!string.IsNullOrEmpty(myCSR))
                    {
                        _logger.LogTrace("Created a CSR.");
                    }
                    else
                    {
                        _logger.LogError("The returned result is empty, resulting in no CSR created.");
                    }
                }
                else // _results.Count > 1
                {
                    var messages = string.Join(Environment.NewLine, _results.Select(r => r?.ToString()));
                    errorMsg = "Multiple results returned, indicating potential errors and no CSR was created.\n";
                    errorMsg += $"Details:{Environment.NewLine}{messages}";
                    _logger.LogError(errorMsg);

                    throw new ApplicationException(errorMsg);

                }

                return myCSR;
            }
            catch (ApplicationException appEx)
            {
                throw new Exception(appEx.Message);
            }
            catch (Exception ex)
            {
                var failureMessage = $"ReEnrollment error at Creating CSR with error: '{ex.Message}'";
                _logger.LogError(LogHandler.FlattenException(ex));

                throw new Exception(failureMessage);
            }
        }

        private string ImportCertificate(byte[] certificateRawData, string storeName, string privateKeyPermission = null)
        {
            try
            {
                string myThumbprint = "";
                _privateKeyAclWarning = null;

                _logger.LogTrace("Entering ReEnrollment function: ImportCertificate");

                // Set the parameters for the function
                var parameters = new Dictionary<string, object>
                {
                    { "rawData", certificateRawData },
                    { "storeName", storeName }
                };

                if (!string.IsNullOrEmpty(privateKeyPermission)) { parameters.Add("PrivateKeyPermission", privateKeyPermission); }

                _logger.LogTrace("Attempting to execute PS function (Import-KeyfactorSignedCertificate)");
                _results = _psHelper.ExecutePowerShell("Import-KeyfactorSignedCertificate", parameters);
                _logger.LogTrace("Returned from executing PS function (Import-KeyfactorSignedCertificate)");

                // The first object returned is the thumbprint. An optional second
                // object is a private key ACL warning message (see
                // Import-KeyfactorSignedCertificate.ps1) which is surfaced as a
                // non-fatal Warning rather than failing the re-enrollment.
                if (_results != null && _results.Count > 0)
                {
                    myThumbprint = _results[0].ToString();
                    _logger.LogTrace($"Imported the CSR and returned the following thumbprint: {myThumbprint}");

                    if (_results.Count > 1 && _results[1] != null)
                    {
                        _privateKeyAclWarning = _results[1].ToString();
                        _logger.LogWarning(_privateKeyAclWarning);
                    }
                }
                else
                {
                    _logger.LogError("No results were returned, resulting in no CSR created.");
                }

                return myThumbprint;

            }
            catch (Exception ex)
            {
                var failureMessage = $"ReEnrollment error while attempting to import the certificate with error: '{LogHandler.FlattenException(ex)}'";
                _logger.LogError(failureMessage);

                throw new Exception(failureMessage);
            }
        }

        public string ResolveSANString(ReenrollmentJobConfiguration config)
        {
            if (config == null)
                throw new ArgumentNullException(nameof(config));

            string sourceUsed;
            string sanValue = string.Empty;

            if (config.SANs != null && config.SANs.Count > 0)
            {
                var builder = new SANBuilder(config.SANs);
                sanValue = builder.BuildSanString();
                sourceUsed = "config.SANs (preferred)";
            }
            else if (config.JobProperties != null &&
                config.JobProperties.TryGetValue("SAN", out object legacySanValue) &&
                    (legacySanValue is not null && !string.IsNullOrWhiteSpace(legacySanValue.ToString())))
            {
                sanValue = legacySanValue.ToString().Trim();
                sourceUsed = "config.JobProperties[\"SAN\"] (legacy)";
            }
            else
            {
                sanValue = string.Empty;
                sourceUsed = "none (no SANs provided)";
            }

            _logger.LogTrace($"[SAN Resolver] Source used: {sourceUsed}");
            if (!string.IsNullOrEmpty(sanValue))
                _logger.LogTrace($"[SAN Resolver] Value: {sanValue}");
            else
                _logger.LogTrace("[SAN Resolver] No SAN values found.");

            return sanValue;
        }
    }
}
