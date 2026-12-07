# Adds writers and artists from Metron to Browse/creators.json.
# Reads the credits of the first issue of each reading order (one Metron call per order, 3 s apart).
#   ./Add-CreatorsFromMetron.ps1                          # every order no creator lists yet
#   ./Add-CreatorsFromMetron.ps1 -OrderId daredevil-2023  # just these orders (events too)
#   ./Add-CreatorsFromMetron.ps1 -All                     # recheck every non-event order
#   -Roles Writer,Artist,Penciller                        # Metron roles to keep (default)
# Events are skipped unless named with -OrderId: their first issue is often a tie-in.
# Then run Build-ReadingOrderIndex.ps1 (the GitHub Action does this for you).
param(
    [string[]] $OrderId,
    [switch]   $All,
    [string[]] $Roles = @('Writer', 'Artist', 'Penciller')
)
$root = Split-Path $PSScriptRoot -Parent
. "$PSScriptRoot/BrowseJson.ps1"
if (-not $env:GITHUB_ACTIONS) {
    git -C $root pull --rebase --autostash --quiet
}

# Login: GitHub secrets when running in the Action, otherwise ask
if ($env:METRON_USERNAME -and $env:METRON_PASSWORD) {
    $user = $env:METRON_USERNAME
    $pass = $env:METRON_PASSWORD
} else {
    $cred = Get-Credential -Message "Metron login"
    $user = $cred.UserName
    $pass = $cred.GetNetworkCredential().Password
}
$auth    = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${user}:$pass"))
$headers = @{ Authorization = "Basic $auth"; "User-Agent" = "TiamatComics/0.1" }
$base    = "https://metron.cloud/api"

$path = "$root/Browse/creators.json"
$data = Get-Content $path -Raw | ConvertFrom-Json
$creators = [System.Collections.Generic.List[object]]::new()
foreach ($c in @($data.creators)) {
    if ($null -eq $c) { continue }
    foreach ($p in 'roles', 'orders') {
        if (-not $c.PSObject.Properties[$p]) { $c | Add-Member -NotePropertyName $p -NotePropertyValue @() }
    }
    $creators.Add($c)
}

function Get-Slug([string] $Name) {
    $plain = $Name.Normalize([Text.NormalizationForm]::FormD) -replace '\p{Mn}', ''
    ($plain.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
}

# Which reading orders to look up
$orders = @(Get-ChildItem "$root/ReadingOrders" -Recurse -Filter *.json |
            ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json })
$credited = @($creators | ForEach-Object { $_.orders }) | Sort-Object -Unique
$todo = if ($OrderId) {
    $orders | Where-Object { $_.id -in $OrderId }
} else {
    $orders | Where-Object { $_.category -ne 'event' -and ($All -or $_.id -notin $credited) }
}
$todo = @($todo)
Write-Host "$($todo.Count) reading order(s) to look up"

$added = 0
foreach ($o in $todo) {
    $first = @($o.entries | Where-Object { $_.metronId }) | Select-Object -First 1
    if (-not $first) { Write-Host "  $($o.id): no Metron issue, skipped"; continue }
    try {
        $issue = Invoke-RestMethod -Headers $headers -Uri "$base/issue/$($first.metronId)/"
    } catch {
        Write-Warning "$($o.id): $($_.Exception.Message)"
        Start-Sleep -Seconds 3
        continue
    }
    $names = @()
    foreach ($credit in @($issue.credits)) {
        $name = if ($credit.creator -is [string]) { $credit.creator } else { $credit.creator.name }
        $creditRoles = @($credit.role | ForEach-Object { if ($_ -is [string]) { $_ } else { $_.name } }) |
                       Where-Object { $_ -in $Roles } |
                       ForEach-Object { if ($_ -eq 'Penciller') { 'Artist' } else { $_ } }
        if (-not $name -or -not $creditRoles) { continue }

        $id = Get-Slug $name
        $c  = $creators | Where-Object { $_.id -eq $id -or $_.name -eq $name } | Select-Object -First 1
        if (-not $c) {
            $c = [pscustomobject][ordered]@{ id = $id; name = $name; roles = @(); orders = @() }
            $creators.Add($c)
        }
        $c.roles = @(@($c.roles) + @($creditRoles) | Sort-Object -Unique)
        if ($o.id -notin @($c.orders)) { $c.orders = @(@($c.orders) + $o.id); $added++ }
        $names += $name
    }
    Write-Host "  $($o.id): $(($names | Sort-Object -Unique) -join ', ')"
    Start-Sleep -Seconds 3   # Metron allows 20 requests a minute
}

$sorted = @($creators | Sort-Object name)
Save-BrowseFile -Path $path -About $data.about -Key 'creators' -Items $sorted
Write-Host "Saved $path ($($sorted.Count) creators, $added new credit(s))"
