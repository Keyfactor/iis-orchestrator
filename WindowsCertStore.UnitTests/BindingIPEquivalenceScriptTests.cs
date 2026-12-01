using System;
using System.IO;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Runtime.InteropServices;
using Keyfactor.Extensions.Orchestrator.WindowsCertStore;
using Microsoft.PowerShell;
using Xunit;

namespace WindowsCertStore.UnitTests
{
    /// <summary>
    /// Invokes the Test-BindingIPEquivalent PowerShell helper in-process to
    /// verify a blank/null IP address and '*' (All Unassigned) are treated
    /// as equivalent, while distinct real IP addresses are not. This guards
    /// against regressions in the duplicate-binding fix (empty IP vs '*').
    ///
    /// Windows-only, consistent with the other in-process PowerShell script
    /// tests in this project.
    /// </summary>
    public class BindingIPEquivalenceScriptTests
    {
        [Theory]
        [InlineData("", "*", true)]
        [InlineData("*", "", true)]
        [InlineData(null, "*", true)]
        [InlineData("*", "*", true)]
        [InlineData("", "", true)]
        [InlineData(null, null, true)]
        [InlineData("10.0.0.5", "10.0.0.5", true)]
        [InlineData("10.0.0.5", "10.0.0.6", false)]
        [InlineData("10.0.0.5", "*", false)]
        [InlineData("10.0.0.5", "", false)]
        [InlineData("FE80::1", "fe80::1", true)]
        public void TestBindingIPEquivalent_TreatsBlankAndStarAsEquivalent(string? ip1, string? ip2, bool expected)
        {
            if (!RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
            {
                return; // Extension is Windows-only.
            }

            using var ps = CreateSessionWithHelper();

            var command = ps.AddCommand("Test-BindingIPEquivalent");
            if (ip1 != null)
            {
                command.AddParameter("IPAddress1", ip1);
            }
            if (ip2 != null)
            {
                command.AddParameter("IPAddress2", ip2);
            }

            var results = ps.Invoke();

            Assert.False(ps.HadErrors,
                $"Unexpected errors: {string.Join("; ", ps.Streams.Error.Select(e => e.ToString()))}");
            Assert.Single(results);
            Assert.Equal(expected, (bool)results[0].BaseObject);
        }

        // ---- helpers ---------------------------------------------------------

        private static PowerShell CreateSessionWithHelper()
        {
            string scriptsRoot = PSHelper.FindScriptsDirectory(
                AppDomain.CurrentDomain.BaseDirectory, "PowerShell");

            Assert.False(string.IsNullOrEmpty(scriptsRoot),
                "Could not locate the PowerShell scripts folder in the test output directory.");

            string scriptPath = Path.Combine(
                scriptsRoot, "Keyfactor.WinCert.IIS", "Private", "Test-BindingIPEquivalent.ps1");

            Assert.True(File.Exists(scriptPath),
                $"Test-BindingIPEquivalent.ps1 was not found at expected path: {scriptPath}");

            var iss = InitialSessionState.CreateDefault();
            iss.ExecutionPolicy = ExecutionPolicy.Bypass;
            var runspace = RunspaceFactory.CreateRunspace(iss);
            runspace.Open();

            var ps = PowerShell.Create();
            ps.Runspace = runspace;

            // Dot-source the single private helper script; it has no
            // dependencies on the rest of the module.
            ps.AddScript($". '{scriptPath}'").Invoke();

            if (ps.HadErrors)
            {
                string errors = string.Join("; ", ps.Streams.Error.Select(e => e.ToString()));
                throw new InvalidOperationException($"Failed to dot-source '{scriptPath}': {errors}");
            }

            ps.Commands.Clear();
            ps.Streams.ClearStreams();
            return ps;
        }
    }
}
