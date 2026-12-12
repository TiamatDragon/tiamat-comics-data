# Adds a picture URL from Metron to each character (or creator) in the Browse folder that has none.
#   ./Add-BrowseImages.ps1                    # characters (looks in Metron's characters, then teams)
#   ./Add-BrowseImages.ps1 -File creators     # creators
#   ./Add-BrowseImages.ps1 -Id venom -Force   # just these ids, replacing any picture they have
# When Metron has several matches the script lists them and skips that entry. Pick one by adding
#   "metronId": 1234   (and "metronType": "team" for a team)  to the entry, then run again.
# Your own picture instead: put the file in Browse/images/ and set "image": "images/venom.jpg",
# or set "image" to any https URL. The script never replaces those unless you use -Force.
#
# A picture from anywhere on the internet (no Metron login needed):
#   ./Add-BrowseImages.ps1 -Id captain-marvel -Url "https://…/captain-marvel.jpg"            # link to it
#   ./Add-BrowseImages.ps1 -Id captain-marvel -Url "https://…/captain-marvel.jpg" -Download  # keep a copy in Browse/images
# The link must be the picture itself (right-click it > Copy Image Address), not the page it's on.
param(
    [ValidateSet('characters', 'creators')] [string] $File = 'characters',
    [string[]] $Id,
    [switch]   $Force,
    [string]   $Url,
    [switch]   $Download
)
$root = Split-Path $PSScriptRoot -Parent
. "$PSScriptRoot/BrowseJson.ps1"
if (-not $env:GITHUB_ACTIONS) {
    git -C $root pull --rebase --autostash --quiet
}

# -Url: set one entry's picture by hand, after checking the link really is a picture
if ($Url) {
    if (@($Id).Count -ne 1) { throw "Use -Url with exactly one -Id, e.g. -Id captain-marvel -Url https://..." }
    $path  = "$root/Browse/$File.json"
    $data  = Get-Content $path -Raw | ConvertFrom-Json
    $items = @($data.$File)
    $item  = $items | Where-Object { $_.id -eq $Id[0] } | Select-Object -First 1
    if (-not $item) { throw "No entry with id '$($Id[0])' in $File.json" }

    $tmp = New-TemporaryFile
    try {
        $resp = Invoke-WebRequest -Uri $Url -OutFile $tmp -PassThru -UserAgent 'Mozilla/5.0 TiamatComics/0.1'
    } catch {
        Remove-Item $tmp -ErrorAction SilentlyContinue
        throw "Couldn't download that link: $($_.Exception.Message)"
    }
    $type = "$($resp.Headers['Content-Type'])"
    if ($type -notmatch 'image/') {
        Remove-Item $tmp -ErrorAction SilentlyContinue
        throw "That link is a web page ($type), not a picture. Open the picture, right-click it and choose Copy Image Address."
    }

    $value = $Url
    if ($Download) {
        $ext = switch -Regex ($type) { 'png' { 'png'; break } 'webp' { 'webp'; break } 'gif' { 'gif'; break } default { 'jpg' } }
        $value = "images/$($item.id).$ext"
        New-Item -ItemType Directory "$root/Browse/images" -Force | Out-Null
        Move-Item $tmp "$root/Browse/$value" -Force
    } else {
        Remove-Item $tmp -ErrorAction SilentlyContinue
    }

    $item | Add-Member -NotePropertyName image -NotePropertyValue $value -Force
    Save-BrowseFile -Path $path -About $data.about -Key $File -Items $items
    Write-Host "$($item.id): image set to $value ($type). Commit and push to update the app."
    return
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

function Invoke-Metron([string] $Uri) {
    $r = Invoke-RestMethod -Headers $headers -Uri $Uri
    Start-Sleep -Seconds 3   # Metron allows 20 requests a minute
    $r
}

# Exact name first; otherwise names like "Storm (Ororo Munroe)"
function Find-Candidates([string] $Type, [string] $Name) {
    $r     = Invoke-Metron "$base/$Type/?name=$([uri]::EscapeDataString($Name))"
    $all   = @($r.results)
    $exact = @($all | Where-Object { $_.name -eq $Name })
    if ($exact.Count) { return $exact }
    @($all | Where-Object { $_.name -like "$Name (*" })
}

$path = "$root/Browse/$File.json"
$data = Get-Content $path -Raw | ConvertFrom-Json
$items = @($data.$File)
$types = if ($File -eq 'creators') { @('creator') } else { @('character', 'team') }

$updated = 0
foreach ($item in $items) {
    if ($Id -and $item.id -notin $Id) { continue }
    if ($item.image -and -not $Force) { continue }

    $match = $null
    if ($item.metronId) {
        $type  = if ($item.metronType) { $item.metronType } else { $types[0] }
        $match = [pscustomobject]@{ id = $item.metronId; type = $type }
    } else {
        foreach ($type in $types) {
            $found = Find-Candidates $type $item.name
            if ($found.Count -eq 1) { $match = [pscustomobject]@{ id = $found[0].id; type = $type }; break }
            if ($found.Count -gt 1) {
                Write-Host "  $($item.id): several Metron ${type}s match. Add `"metronId`" (and `"metronType`": `"$type`") to pick one:"
                $found | ForEach-Object { Write-Host "      $($_.id)  $($_.name)" }
                $match = 'ambiguous'
                break
            }
        }
    }
    if ($match -eq 'ambiguous') { continue }
    if (-not $match) { Write-Host "  $($item.id): not found on Metron"; continue }

    try {
        $detail = Invoke-Metron "$base/$($match.type)/$($match.id)/"
    } catch {
        Write-Warning "$($item.id): $($_.Exception.Message)"
        continue
    }
    if (-not $detail.image) { Write-Host "  $($item.id): Metron has no picture for $($detail.name)"; continue }

    $item | Add-Member -NotePropertyName image -NotePropertyValue $detail.image -Force
    if (-not $item.metronId) {
        $item | Add-Member -NotePropertyName metronId -NotePropertyValue $match.id -Force
        if ($match.type -ne $types[0]) {
            $item | Add-Member -NotePropertyName metronType -NotePropertyValue $match.type -Force
        }
    }
    Write-Host "  $($item.id): $($detail.image)"
    $updated++
}

Save-BrowseFile -Path $path -About $data.about -Key $File -Items $items
Write-Host "Saved $path ($updated picture(s) added). Run Build-ReadingOrderIndex.ps1 or push to rebuild."
