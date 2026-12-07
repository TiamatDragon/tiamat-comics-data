# Shared helper: saves a Browse file with one character/creator per line, so it stays easy to edit by hand.
#   . "$PSScriptRoot/BrowseJson.ps1"
#   Save-BrowseFile -Path $path -About $data.about -Key 'characters' -Items $items
function Save-BrowseFile([string] $Path, [string] $About, [string] $Key, [object[]] $Items) {
    $lines = @($Items | ForEach-Object { '    ' + ($_ | ConvertTo-Json -Depth 4 -Compress) })
    $text  = "{`n  `"about`": $($About | ConvertTo-Json),`n  `"$Key`": [`n" +
             ($lines -join ",`n") + "`n  ]`n}`n"
    Set-Content -Path $Path -Value $text -NoNewline
}
