# Offline inventory identities deliberately exclude per-run TRX GUIDs.
Set-StrictMode -Version Latest

function Assert-PublicCiInventoryKeys($Value,[string[]]$Keys,[string]$Code='SF-CI-INVENTORY') {
    # A JSON key named "count" shadows Hashtable.Count in PowerShell.
    if($Value -isnot [Collections.IDictionary]){throw $Code}
    $actual=@($Value.GetEnumerator()|ForEach-Object Key)
    if(!(Assert-PublicPostgreSqlExact $actual $Keys)){throw $Code}
}

function Test-PublicCiInventoryEqual([string[]]$Left,[string[]]$Right) {
    if($Left.Count -ne $Right.Count){return $false}
    $a=[string[]]$Left.Clone();$b=[string[]]$Right.Clone()
    [Array]::Sort($a,[StringComparer]::Ordinal);[Array]::Sort($b,[StringComparer]::Ordinal)
    for($i=0;$i -lt $a.Length;$i++){if($a[$i] -cne $b[$i]){return $false}}
    return $true
}

function ConvertFrom-PublicCiInventoryJson([byte[]]$Bytes,[int]$Limit,[string]$Code) {
    try{
        if(!$Bytes.Length -or $Bytes.Length -gt $Limit){throw $Code}
        $text=[Text.UTF8Encoding]::new($false,$true).GetString($Bytes)
        $document=[Text.Json.JsonDocument]::Parse($text,[Text.Json.JsonDocumentOptions]@{MaxDepth=12})
        function Assert-UniqueJsonKeys($Element){
            if($Element.ValueKind -eq [Text.Json.JsonValueKind]::Object){
                $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                foreach($property in $Element.EnumerateObject()){if(!$seen.Add($property.Name)){throw $Code};Assert-UniqueJsonKeys $property.Value}
            }elseif($Element.ValueKind -eq [Text.Json.JsonValueKind]::Array){foreach($item in $Element.EnumerateArray()){Assert-UniqueJsonKeys $item}}
        }
        try{Assert-UniqueJsonKeys $document.RootElement}finally{$document.Dispose()}
        ConvertFrom-Json -InputObject $text -AsHashtable -NoEnumerate
    }catch{throw $Code}
}

function Assert-PublicCiInventoryChange($Change) {
    Assert-PublicCiInventoryKeys $Change @('kind','from','to','count','justificationSha256') 'SF-CI-CHANGES'
    if($Change.kind -isnot [string] -or $Change.from -isnot [string] -or ($Change.kind -ceq 'rename' -and $Change.to -isnot [string]) -or $Change.justificationSha256 -isnot [string]){throw 'SF-CI-CHANGES'}
    if($Change.kind -cnotin @('remove','rename') -or ($Change.count -isnot [long] -and $Change.count -isnot [int]) -or $Change.count -le 0 -or $Change.justificationSha256 -cnotmatch '^[0-9a-f]{64}$'){throw 'SF-CI-CHANGES'}
    foreach($identity in @($Change.from)+$(if($Change.kind -ceq 'rename'){@($Change.to)}else{@()})){
        if($identity -isnot [string] -or $identity -cnotmatch '\A(?<assembly>LogicGate\.SiteFactory\.[A-Za-z0-9.]+\.Tests)::(?<method>LogicGate\.SiteFactory\.[A-Za-z0-9_.+]+\.[A-Za-z0-9_]+)\(case-sha256:[0-9a-f]{64}\)\z'){throw 'SF-CI-CHANGES'}
        $owner=$Matches.assembly;$method=$Matches.method
        if(@((Get-PublicCiProjects|Where-Object Offline).Assembly) -cnotcontains $owner -or !(Test-PublicCiQualifiedMethod $method)){throw 'SF-CI-CHANGES'}
    }
    if($Change.kind -ceq 'remove' -and $null -ne $Change.to){throw 'SF-CI-CHANGES'}
}

function Test-PublicCiQualifiedMethod([string]$Method,[string[]]$Namespaces=@((Get-PublicCiProjects|Where-Object Offline).Assembly)) {
    if($Method -cnotmatch '^LogicGate\.SiteFactory\.[A-Za-z0-9_.+]+\.[A-Za-z0-9_]+$'){return $false}
    foreach($namespace in $Namespaces){if($Method.StartsWith($namespace+'.',[StringComparison]::Ordinal)){return $true}}
    return $false
}

function ConvertTo-PublicCiInventory([string[]]$Names,[string]$Assembly,[switch]$Archived) {
    $namespaces=@((Get-PublicCiProjects|Where-Object Offline).Assembly)
    if($namespaces -cnotcontains $Assembly){throw 'SF-CI-CASE-IDENTITY'}
    $identities=[string[]]@(foreach($name in $Names){
        $canonical=Get-PublicCiCanonicalName $name
        $method=$canonical.Split('(')[0]
        if(!(Test-PublicCiQualifiedMethod $method $namespaces)){throw 'SF-CI-CASE-IDENTITY'}
        if($Archived){
            if($canonical -cnotmatch ('\A'+[regex]::Escape($method)+'\(case-sha256:(?<digest>[0-9a-f]{64});id:[0-9a-f-]{36}\)\z')){throw 'SF-CI-CASE-IDENTITY'}
            $digest=$Matches.digest
        }else{$digest=Get-PublicCiCaseHash $canonical}
        $Assembly+'::'+$method+'(case-sha256:'+$digest+')'
    })
    [Array]::Sort($identities,[StringComparer]::Ordinal)
    $identities
}

function Get-PublicCiDiscoveredNames([string]$OutputText,[string]$Assembly) {
    # Keep the existing VSTest discovery/execution pair. A runner-format change,
    # foreign namespace or empty discovery must fail closed, not shorten B or C.
    $lines=@($OutputText -split '\r?\n'|Where-Object {$_ -cmatch '^    \S'})
    if(!$lines.Count -or @($lines|Where-Object {!$_.StartsWith('    LogicGate.SiteFactory.',[StringComparison]::Ordinal)}).Count){throw 'SF-CI-DISCOVERY'}
    $names=@($lines|ForEach-Object {$_.Substring(4)})
    [void]@(ConvertTo-PublicCiInventory $names $Assembly)
    $names
}



function Resolve-PublicCiReference([string]$Root,[string]$Commit,[string]$Repository,[string]$EventName,$Event,[string]$Ref,[string]$ExplicitBase) {
    try{
        if(((Invoke-PublicCiGit $Root @('rev-parse','HEAD')) -join '') -cne $Commit){throw 'SF-CI-BASE'}
        $origin=(Invoke-PublicCiGit $Root @('remote','get-url','origin')) -join ''
        if($Repository -cnotmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' -or $origin -cnotin @(('https://github.com/'+$Repository),('https://github.com/'+$Repository+'.git'))){throw 'SF-CI-BASE'}
        $parents=@(Get-PublicCiCommitParents $Root $Commit)
        if($EventName){
            if($Event.repository.full_name -cne $Repository){throw 'SF-CI-BASE'}
            switch -CaseSensitive ($EventName){
                'pull_request' {
                    $base=$Event.pull_request.base.sha
                    if($Event.pull_request.base.repo.full_name -cne $Repository -or $Event.pull_request.base.ref -cne 'main' -or
                        $Ref -cne ('refs/pull/'+$Event.number+'/merge') -or $parents.Count -ne 2 -or $parents[0] -cne $base -or $parents[1] -cne $Event.pull_request.head.sha){throw 'SF-CI-BASE'}
                }
                'push' {
                    $base=$Event.before
                    if($Ref -cne 'refs/heads/main' -or $Event.ref -cne $Ref -or $Event.after -cne $Commit -or $Event.deleted -cne $false -or $Event.forced -cne $false){throw 'SF-CI-BASE'}
                }
                'workflow_dispatch' {
                    $base=$Event.inputs.base_sha
                    if($Ref -cnotmatch '^refs/(heads|tags)/.+$'){throw 'SF-CI-BASE'}
                    [void](Invoke-PublicCiGit $Root @('check-ref-format',$Ref))
                    if($Event.ref -cnotin @($Ref,($Ref -creplace '^refs/(heads|tags)/',''))){throw 'SF-CI-BASE'}
                }
                default {throw 'SF-CI-BASE'}
            }
            if($EventName -cin @('push','workflow_dispatch') -and ((Invoke-PublicCiGit $Root @('rev-parse','--verify',($Ref+'^{commit}'))) -join '') -cne $Commit){throw 'SF-CI-BASE'}
            if($ExplicitBase -and $ExplicitBase -cne $base){throw 'SF-CI-BASE'}
        }else{$base=$ExplicitBase}
        if($base -cnotmatch '^[0-9a-f]{40}$' -or $base -ceq ('0'*40) -or $base -ceq $Commit){throw 'SF-CI-BASE'}
        [void]@(Get-PublicCiCommitParents $Root $base)
        # Depth-one checkouts cannot establish ancestry. The workflow supplies
        # full history for offline/aggregate; missing objects never trigger a fetch
        # of a moving branch or a fallback to HEAD/last-green.
        [void](Invoke-PublicCiGit $Root @('merge-base','--is-ancestor',$base,$Commit))
        return $base
    }catch{throw 'SF-CI-BASE'}
}

function Export-PublicCiReference([string]$Checkout,[string]$Commit,[string]$Destination,[string]$Archive) {
    $export=$Destination+'-export'
    if([IO.Path]::Exists($Destination) -or [IO.Path]::Exists($Archive) -or [IO.Path]::Exists($export)){throw 'SF-CI-BASE'}
    $tree=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach($entry in @(Invoke-PublicCiGit $Checkout @('-c','core.quotepath=false','ls-tree','-r',$Commit))){
        if($entry -cnotmatch '^100(644|755) blob (?<blob>[0-9a-f]{40})\t(?<path>[^"\r\n\t\\]+)$'){throw 'SF-CI-SYMLINK'}
        if(!$tree.TryAdd($Matches.path,$Matches.blob)){throw 'SF-CI-BASE'}
    }
    [void](Invoke-PublicCiGit $Checkout @('archive','--format=zip',('--output='+$Archive),$Commit))
    [IO.Compression.ZipFile]::ExtractToDirectory($Archive,$export)
    # git archive can honor export-ignore/export-subst attributes. Require every
    # exported byte to match its actual tree blob, including non-build inputs.
    $paths=[string[]]@($tree.Keys);[Array]::Sort($paths,[StringComparer]::Ordinal)
    if(@(Get-ChildItem -LiteralPath $export -Recurse -Force -File).Count -ne $paths.Count){throw 'SF-CI-BASE'}
    $inputs=@(foreach($path in $paths){
        $file=Join-Path $export $path
        if(![IO.File]::Exists($file) -or ([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint)){throw 'SF-CI-BASE'}
        '"'+$file.Replace('\','/')+'"'
    })
    $hashes=@(Invoke-PublicCiGit $Checkout @('hash-object','--no-filters','--stdin-paths') -StandardInput $inputs)
    if($hashes.Count -ne $paths.Count){throw 'SF-CI-BASE'}
    for($i=0;$i -lt $paths.Count;$i++){if($hashes[$i] -cne $tree[$paths[$i]]){throw 'SF-CI-BASE'}}
    Assert-PublicCiComposition $export
    [void][IO.Directory]::CreateDirectory($Destination)
    foreach($path in @(Get-PublicCiSourcePaths $export)){
        $source=Join-Path $export $path;$target=Join-Path $Destination $path
        [void][IO.Directory]::CreateDirectory((Split-Path $target));[IO.File]::Copy($source,$target,$false)
        if((Get-FileHash -LiteralPath $source).Hash -cne (Get-FileHash -LiteralPath $target).Hash){throw 'SF-CI-COPY'}
    }
    Assert-PublicCiComposition $Destination
}

function Read-PublicCiInventoryChanges([string]$Candidate,[string]$Reference,[string]$BaseCommit) {
    $relative='tests/PublicCi/offline-inventory-changes.json'
    $path=Join-Path $Candidate $relative;$previous=Join-Path $Reference $relative
    if(![IO.File]::Exists($path)){return @()}
    # An unchanged declaration belongs to history, not to this change. Otherwise
    # its removal would become mandatory maintenance on every subsequent PR.
    if([IO.File]::Exists($previous) -and (Get-FileHash $path).Hash -ceq (Get-FileHash $previous).Hash){return @()}
    try{
        if([IO.FileInfo]::new($path).Length -gt 65536){throw 'SF-CI-CHANGES'}
        $value=ConvertFrom-PublicCiInventoryJson ([IO.File]::ReadAllBytes($path)) 65536 'SF-CI-CHANGES'
        Assert-PublicCiInventoryKeys $value @('schemaVersion','baseCommit','changes') 'SF-CI-CHANGES'
        if($value.schemaVersion -isnot [long] -or $value.schemaVersion -ne 1 -or $value.baseCommit -isnot [string] -or $value.baseCommit -cne $BaseCommit -or $value.changes -isnot [array] -or !$value.changes.Count){throw 'SF-CI-CHANGES'}
        foreach($change in $value.changes){
            Assert-PublicCiInventoryKeys $change @('kind','from','to','count','reason') 'SF-CI-CHANGES'
            if($change.reason -isnot [string] -or $change.reason.Trim().Length -lt 20 -or $change.reason.Length -gt 512 -or $change.reason -match '[\x00-\x1f]'){throw 'SF-CI-CHANGES'}
            # Justification is reviewed in Git, never copied into public evidence.
            $safe=@{kind=$change.kind;from=$change.from;to=$change.to;count=$change.count;justificationSha256=(Get-PublicCiCaseHash $change.reason)}
            Assert-PublicCiInventoryChange $safe
            $safe
        }
    }catch{throw 'SF-CI-CHANGES'}
}

function Get-PublicCiInventoryCounts([object[]]$Suites) {
    $projects=@(Get-PublicCiProjects|Where-Object Offline)
    $namespaces=@($projects.Assembly)
    if($Suites.Count -ne $projects.Count -or !(Assert-PublicPostgreSqlExact @($Suites.assembly) @($projects.Assembly))){throw 'SF-CI-INVENTORY'}
    $counts=[Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    foreach($suite in $Suites){
        Assert-PublicCiInventoryKeys $suite @('assembly','cases')
        if($suite.cases -isnot [array] -or !$suite.cases.Count){throw 'SF-CI-INVENTORY'}
        foreach($identity in $suite.cases){
            if($identity -isnot [string] -or $identity -cnotmatch ('\A'+[regex]::Escape($suite.assembly)+'::(?<method>LogicGate\.SiteFactory\.[A-Za-z0-9_.+]+\.[A-Za-z0-9_]+)\(case-sha256:[0-9a-f]{64}\)\z') -or !(Test-PublicCiQualifiedMethod $Matches.method $namespaces)){throw 'SF-CI-CASE-IDENTITY'}
            if(!$counts.TryAdd($identity,1)){$counts[$identity]++}
        }
    }
    return ,$counts
}

function Assert-PublicCiInventoryProof($Proof,[string]$Commit,[string]$BaseCommit) {
    Assert-PublicCiInventoryKeys $Proof @('schemaVersion','identity','baseCommit','candidateCommit','baseline','candidate','changes')
    if($Proof.identity -isnot [string] -or $Proof.baseCommit -isnot [string] -or $Proof.candidateCommit -isnot [string]){throw 'SF-CI-BASE'}
    if(($Proof.schemaVersion -isnot [long] -and $Proof.schemaVersion -isnot [int]) -or $Proof.schemaVersion -ne 1 -or $Proof.identity -cne 'display-sha256-multiset-v1' -or $Proof.baseCommit -cne $BaseCommit -or $Proof.candidateCommit -cne $Commit -or $BaseCommit -cnotmatch '^[0-9a-f]{40}$' -or $BaseCommit -ceq $Commit){throw 'SF-CI-BASE'}
    $baseline=Get-PublicCiInventoryCounts @($Proof.baseline);$candidate=Get-PublicCiInventoryCounts @($Proof.candidate)
    $removed=[Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    $added=[Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    foreach($key in $baseline.Keys){$n=if($candidate.ContainsKey($key)){$candidate[$key]}else{0};if($baseline[$key] -gt $n){$removed[$key]=$baseline[$key]-$n}}
    foreach($key in $candidate.Keys){$n=if($baseline.ContainsKey($key)){$baseline[$key]}else{0};if($candidate[$key] -gt $n){$added[$key]=$candidate[$key]-$n}}
    if($Proof.changes -isnot [array]){throw 'SF-CI-CHANGES'}
    foreach($change in $Proof.changes){
        Assert-PublicCiInventoryChange $change
        if(!$removed.ContainsKey($change.from) -or $removed[$change.from] -lt $change.count){throw 'SF-CI-CHANGES'}
        if($change.kind -ceq 'rename'){
            if($change.to -isnot [string] -or !$added.ContainsKey($change.to) -or $added[$change.to] -lt $change.count){throw 'SF-CI-CHANGES'}
            $added[$change.to]-=$change.count
        }elseif($null -ne $change.to){throw 'SF-CI-CHANGES'}
        $removed[$change.from]-=$change.count
    }
    if(@($removed.Values|Where-Object {$_ -ne 0}).Count){throw 'SF-CI-REMOVED'}
}
