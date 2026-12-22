function ConvertTo-NormalizedBindingIP {
	[CmdletBinding()]
	[OutputType([string])]
	param (
		[Parameter(Mandatory = $false)]
		[AllowEmptyString()]
		[AllowNull()]
		[string]$IPAddress
	)

	# IIS/http.sys treat a blank IP address (null, empty, or whitespace-only) and
	# '*' (All Unassigned) as equivalent. This is the single source of truth for
	# that normalization, used consistently across inventory, removal, and
	# creation so behavior cannot drift between those scripts.
	if ([string]::IsNullOrWhiteSpace($IPAddress) -or $IPAddress -eq '*') {
		return '*'
	}
	return $IPAddress
}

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
	$normalized1 = ConvertTo-NormalizedBindingIP -IPAddress $IPAddress1
	$normalized2 = ConvertTo-NormalizedBindingIP -IPAddress $IPAddress2

	return [string]::Equals($normalized1, $normalized2, [System.StringComparison]::OrdinalIgnoreCase)
}
