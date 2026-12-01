function Test-BindingIPEquivalent {
	[CmdletBinding()]
	[OutputType([bool])]
	param (
		[Parameter(Mandatory = $false)]
		[AllowEmptyString()]
		[AllowNull()]
		[string]$IPAddress1,

		[Parameter(Mandatory = $false)]
		[AllowEmptyString()]
		[AllowNull()]
		[string]$IPAddress2
	)

	# IIS/http.sys treat a blank IP address and '*' (All Unassigned) as equivalent.
	# Normalize both empty/null and '*' to the same sentinel value before comparing,
	# so legacy bindings created with a blank IP are recognized as matching bindings
	# that use the current default of '*'.
	$normalize = {
		param($value)
		if ([string]::IsNullOrWhiteSpace($value) -or $value -eq '*') {
			return '*'
		}
		return $value
	}

	$normalized1 = & $normalize $IPAddress1
	$normalized2 = & $normalize $IPAddress2

	return [string]::Equals($normalized1, $normalized2, [System.StringComparison]::OrdinalIgnoreCase)
}
