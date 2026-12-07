# Combines every reading order into reading-orders.json, the single file the app downloads.
# Also resolves Browse/characters.json and Browse/creators.json into lists of reading-order ids,
# which the app uses for its Characters and Creators lists.
$root   = Split-Path $PSScriptRoot -Parent
$orders = @(Get-ChildItem "$root/ReadingOrders" -Recurse -Filter *.json |
            Sort-Object FullName |
            ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json })

$byId = @{}
foreach ($o in $orders) {
    if ($byId.ContainsKey($o.id)) { Write-Warning "Duplicate reading-order id '$($o.id)'" }
    $byId[$o.id] = $o
}

# Whole word, any case: "Venom" matches "Venom: Lethal Protector" but not "Black Widow: Venomous"
function Test-TitleMatch([string] $Title, [string] $Text) {
    $Title -match "(?i)(?<![\w-])$([regex]::Escape($Text))(?![\w-])"
}

# Turns one Browse file into [{ id, name, roles?, orderIds }]
function Resolve-BrowseFile([string] $Path, [string] $Key) {
    if (-not (Test-Path $Path)) { return }
    $items = (Get-Content $Path -Raw | ConvertFrom-Json).$Key
    $seen  = @{}
    foreach ($item in $items) {
        if ($seen.ContainsKey($item.id)) { Write-Warning "${Key}: duplicate id '$($item.id)'" }
        $seen[$item.id] = $true

        $hits = [System.Collections.Generic.List[string]]::new()
        foreach ($o in $orders) {
            foreach ($m in @($item.match)) {
                if ($m -and (Test-TitleMatch $o.title $m)) {
                    if (-not $hits.Contains($o.id)) { $hits.Add($o.id) }
                    break
                }
            }
        }
        foreach ($id in @($item.orders)) {
            if (-not $id) { continue }
            if (-not $byId.ContainsKey($id)) { Write-Warning "$Key/$($item.id): no reading order with id '$id'"; continue }
            if (-not $hits.Contains($id)) { $hits.Add($id) }
        }
        foreach ($id in @($item.exclude)) { if ($id) { [void] $hits.Remove($id) } }
        if ($hits.Count -eq 0) { Write-Warning "$Key/$($item.id): matches no reading orders yet" }

        $entry = [ordered]@{ id = $item.id; name = $item.name }
        if ($item.roles) { $entry.roles = @($item.roles) }
        if ($item.image) {
            # "images/venom.jpg" is a file in Browse/; the app loads it from GitHub
            if ($item.image -notmatch '^https?://' -and -not (Test-Path (Join-Path $root "Browse/$($item.image)"))) {
                Write-Warning "$Key/$($item.id): no file Browse/$($item.image)"
            }
            $entry.image = $item.image
        }
        $entry.orderIds = @($hits)
        $entry
    }
}

$characters = @(Resolve-BrowseFile "$root/Browse/characters.json" 'characters')
$creators   = @(Resolve-BrowseFile "$root/Browse/creators.json"   'creators')

[ordered]@{
    orders     = $orders
    characters = $characters
    creators   = $creators
} | ConvertTo-Json -Depth 8 | Set-Content "$root/reading-orders.json"
Write-Host "reading-orders.json: $($orders.Count) reading orders, $($characters.Count) characters, $($creators.Count) creators"
