[CmdletBinding()]
param([string]$RepositoryRoot=(Join-Path $PSScriptRoot '../..'))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. (Join-Path $RepositoryRoot 'scripts/public-ci/PublicCiProof.ps1')
. (Join-Path $RepositoryRoot 'scripts/public-ci/OfflineInventoryProof.ps1')
$checks=0
function Check([bool]$Value,[string]$Name){if(!$Value){throw ('SF-CI-TEST '+$Name)};$script:checks++}
function Reject([scriptblock]$Action,[string]$Name,[string]$Code){
    $failed=$false;try{& $Action|Out-Null}catch{$failed=(!$Code -or $_.Exception.Message -ceq $Code)}
    Check $failed $Name
}
function Copy-Proof($Value){ConvertFrom-Json -InputObject ($Value|ConvertTo-Json -Depth 12) -AsHashtable}
$temporary=Join-Path ([IO.Path]::GetTempPath()) ('sitefactory-ci-tests-'+[Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($temporary)
try{
    $loader=Join-Path $temporary 'loader'
    foreach($relative in @('scripts/public-ci/PublicCiProof.ps1','tests/PostgreSql/Public/PostgreSqlProof.ps1')){
        $target=Join-Path $loader $relative;[void][IO.Directory]::CreateDirectory((Split-Path $target));[IO.File]::Copy((Join-Path $RepositoryRoot $relative),$target)
    }
    [IO.File]::WriteAllText((Join-Path $loader 'scripts/public-ci/OfflineInventoryProof.ps1'),"throw 'Unverified inventory helper executed'")
    $driver=Join-Path $loader 'load.ps1'
    [IO.File]::WriteAllText($driver,"`$ErrorActionPreference='Stop';. (Join-Path `$PSScriptRoot 'scripts/public-ci/PublicCiProof.ps1')")
    $info=[Diagnostics.ProcessStartInfo]::new('pwsh');$info.UseShellExecute=$false;$info.CreateNoWindow=$true;$info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
    foreach($argument in @('-NoProfile','-File',$driver)){[void]$info.ArgumentList.Add($argument)}
    $process=[Diagnostics.Process]::Start($info)
    try{
        $stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync()
        if(!$process.WaitForExit(15000)){$process.Kill($true);$process.WaitForExit();throw 'SF-CI-TEST bounded library loader'}
        Check ($process.ExitCode -eq 0 -and !$stdout.GetAwaiter().GetResult() -and !$stderr.GetAwaiter().GetResult()) 'legacy proof library never executes an unchecked inventory helper'
    }finally{$process.Dispose()}
    $assembly='LogicGate.SiteFactory.Domain.Tests'
    $names=@(($assembly+'.Fixture.First'),($assembly+'.Fixture.Theory(value: "not-for-publication")'),($assembly+'.Fixture.Theory(value: "not-for-publication")'))
    $cases=@(ConvertTo-PublicCiInventory $names $assembly)
    Check ($cases.Count -eq 3 -and @($cases|Sort-Object -Unique).Count -eq 2) 'identity preserves multiplicities'
    Check (!(($cases -join '').Contains('not-for-publication'))) 'inventory never contains inline values'
    $sharedMethod='LogicGate.SiteFactory.Cli.Tests.Fixture.Shared'
    $linked=@(ConvertTo-PublicCiInventory @($sharedMethod) 'LogicGate.SiteFactory.Runtime.Contracts.Tests')[0]
    $direct=@(ConvertTo-PublicCiInventory @($sharedMethod) 'LogicGate.SiteFactory.Cli.Tests')[0]
    Check ($linked -cne $direct) 'linked test namespaces keep their actual assembly owner'
    $archived=@($names|ForEach-Object {$method=$_.Split('(')[0];$method+'(case-sha256:'+(Get-PublicCiCaseHash $_)+';id:'+([Guid]::NewGuid().ToString('D'))+')'})
    Check (Test-PublicCiInventoryEqual $cases @(ConvertTo-PublicCiInventory $archived $assembly -Archived)) 'TRX transport GUIDs are not persistent identity'
    $listing="Test runner banner`n"+(@($names|ForEach-Object {'    '+$_}) -join "`n")
    Check (Test-PublicCiInventoryEqual @(Get-PublicCiDiscoveredNames $listing $assembly) $names) 'existing discovery format preserves repeated names'
    foreach($bad in @('banner only',"    Foreign.Tests.Test",("    "+$assembly+'.Fixture.First'+"`n    Unexpected.Test"))){Reject {Get-PublicCiDiscoveredNames $bad $assembly} 'empty/foreign/partially recognized discovery is rejected' 'SF-CI-DISCOVERY'}
    $baseline=@(Get-PublicCiProjects|Where-Object Offline|ForEach-Object {@{assembly=$_.Assembly;cases=@(ConvertTo-PublicCiInventory @(($_.Assembly+'.Fixture.First'),($_.Assembly+'.Fixture.Second')) $_.Assembly)}})
    $commit='a'*40;$base='b'*40
    $proof=@{schemaVersion=1;identity='display-sha256-multiset-v1';baseCommit=$base;candidateCommit=$commit;baseline=$baseline;candidate=(Copy-Proof $baseline);changes=@()}
    Assert-PublicCiInventoryProof $proof $commit $base;Check $true 'unchanged dynamic inventories accepted'
    $target=@($proof.candidate|Where-Object assembly -ceq $assembly)[0]
    $target.cases+=@(ConvertTo-PublicCiInventory @(1..10|ForEach-Object {$assembly+'.Fixture.Added'+$_}) $assembly)
    Assert-PublicCiInventoryProof $proof $commit $base;Check $true 'ten successful additional identities need no CI edit'
    $removed=$target.cases[0];$target.cases=@($target.cases|Select-Object -Skip 1)
    Reject {Assert-PublicCiInventoryProof $proof $commit $base} 'addition never compensates a deletion' 'SF-CI-REMOVED'
    $renamed=@(ConvertTo-PublicCiInventory @($assembly+'.Fixture.Renamed') $assembly)[0]
    $target.cases+=@($renamed)
    $declaration=@{kind='rename';from=$removed;to=$renamed;count=1;justificationSha256=('c'*64)}
    $proof.changes=@($declaration)
    Assert-PublicCiInventoryProof $proof $commit $base;Check $true 'exact justified rename accepted'
    $declaration.kind='remove';$declaration.to=$null
    Assert-PublicCiInventoryProof $proof $commit $base;Check $true 'explicit deletion accepted'
    foreach($mutation in @(
        @{key='from';value=$renamed},@{key='kind';value='allow-all'},@{key='count';value=0},
        @{key='count';value=2},@{key='count';value=1.5},@{key='justificationSha256';value='UNKNOWN'},@{key='to';value=$renamed}
    )){
        $bad=Copy-Proof $proof;$bad.changes[0][$mutation.key]=$mutation.value
        Reject {Assert-PublicCiInventoryProof $bad $commit $base} ('incoherent declaration '+$mutation.key) 'SF-CI-CHANGES'
    }
    $bad=Copy-Proof $proof;$bad.changes+=@($bad.changes[0]);Reject {Assert-PublicCiInventoryProof $bad $commit $base} 'duplicate authorization is unused' 'SF-CI-CHANGES'
    $replacement=Copy-Proof $proof;$replacement.candidate=Copy-Proof $baseline;$replacement.changes=@()
    $replacement.candidate[0].cases[0]=@(ConvertTo-PublicCiInventory @($replacement.candidate[0].assembly+'.Fixture.Replacement') $replacement.candidate[0].assembly)[0]
    Reject {Assert-PublicCiInventoryProof $replacement $commit $base} 'constant-count replacement detected' 'SF-CI-REMOVED'
    $bad=Copy-Proof $proof;$bad.candidate[0].cases+=@($bad.candidate[0].cases[0]);$bad.baseline[0].cases+=@($bad.baseline[0].cases[0],$bad.baseline[0].cases[0])
    Reject {Assert-PublicCiInventoryProof $bad $commit $base} 'one lost repeated case is detected' 'SF-CI-REMOVED'
    foreach($key in @('candidateCommit','baseCommit','identity','schemaVersion')){
        $bad=Copy-Proof $proof;$bad[$key]='UNKNOWN';Reject {Assert-PublicCiInventoryProof $bad $commit $base} ('proof rejects '+$key)
    }
    $bad=Copy-Proof $proof;$bad.candidate=@($bad.candidate|Select-Object -Skip 1);Reject {Assert-PublicCiInventoryProof $bad $commit $base} 'missing suite rejected' 'SF-CI-INVENTORY'
    $bad=Copy-Proof $proof;$bad.changes=@($declaration);$bad.candidate=Copy-Proof $baseline;Reject {Assert-PublicCiInventoryProof $bad $commit $base} 'unused declaration rejected' 'SF-CI-CHANGES'

    $candidate=Join-Path $temporary 'candidate';$reference=Join-Path $temporary 'reference'
    foreach($root in @($candidate,$reference)){[void][IO.Directory]::CreateDirectory((Join-Path $root 'tests/PublicCi'))}
    $path=Join-Path $candidate 'tests/PublicCi/offline-inventory-changes.json'
    $manifest=@{schemaVersion=1;baseCommit=$base;changes=@(@{kind='rename';from=$removed;to=$renamed;count=1;reason='Rename the existing test to describe its behavior precisely.'})}
    [IO.File]::WriteAllText($path,($manifest|ConvertTo-Json -Depth 6))
    $changes=@(Read-PublicCiInventoryChanges $candidate $reference $base)
    Check ($changes.Count -eq 1 -and !$changes[0].ContainsKey('reason')) 'justification is validated but only its digest is published'
    Reject {Read-PublicCiInventoryChanges $candidate $reference ('d'*40)} 'active stale declaration rejected' 'SF-CI-CHANGES'
    foreach($field in @('from','to')){
        $bad=Copy-Proof $manifest;$bad.changes[0][$field]=@()
        [IO.File]::WriteAllText($path,($bad|ConvertTo-Json -Depth 6))
        Reject {Read-PublicCiInventoryChanges $candidate $reference $base} 'array cannot replace a declared identity' 'SF-CI-CHANGES'
    }
    $bad=Copy-Proof $manifest;$bad.baseCommit=@()
    [IO.File]::WriteAllText($path,($bad|ConvertTo-Json -Depth 6))
    Reject {Read-PublicCiInventoryChanges $candidate $reference $base} 'empty array cannot bypass exact base' 'SF-CI-CHANGES'
    [IO.File]::WriteAllText($path,($manifest|ConvertTo-Json -Depth 6))
    [IO.File]::Copy($path,(Join-Path $reference 'tests/PublicCi/offline-inventory-changes.json'))
    Check (@(Read-PublicCiInventoryChanges $candidate $reference ('d'*40)).Count -eq 0) 'unchanged historical declaration needs no maintenance'
    [IO.File]::WriteAllText($path,'{"schemaVersion":1,"schemaVersion":1,"baseCommit":"'+$base+'","changes":[]}')
    Reject {Read-PublicCiInventoryChanges $candidate $reference $base} 'duplicate JSON field rejected' 'SF-CI-CHANGES'
    $manifest.changes[0].from='argument-or-path-must-not-be-published'
    [IO.File]::WriteAllText($path,($manifest|ConvertTo-Json -Depth 6))
    Reject {Read-PublicCiInventoryChanges $candidate $reference $base} 'untrusted identities rejected before any proof export' 'SF-CI-CHANGES'
    Reject {ConvertFrom-PublicCiInventoryJson ([Text.Encoding]::UTF8.GetBytes('{"nested":{"a":1,"a":2}}')) 65536 'SF-CI-INVENTORY'} 'nested duplicate key rejected' 'SF-CI-INVENTORY'
    Reject {ConvertFrom-PublicCiInventoryJson ([byte[]]@(255,254)) 65536 'SF-CI-INVENTORY'} 'invalid UTF8 proof rejected' 'SF-CI-INVENTORY'

    # Real Git fixtures verify root, ambient GIT_* isolation, ancestry and event
    # bindings. They never touch a developer checkout or a remote repository.
    $git=Join-Path $temporary 'git';[void][IO.Directory]::CreateDirectory($git)
    $savedGit=@{};foreach($item in @(Get-ChildItem Env:GIT_*)){$savedGit[$item.Name]=$item.Value;Remove-Item -LiteralPath ('Env:'+$item.Name)}
    try{
        & git init -q -b main $git;if($LASTEXITCODE){throw 'SF-CI-TEST git init'}
        foreach($setting in @(@('user.name','CI fixture'),@('user.email','fixture@example.invalid'),@('commit.gpgsign','false'),@('core.hooksPath',(Join-Path $temporary 'no-hooks')))){[void](Invoke-PublicCiGit $git @('config',$setting[0],$setting[1]))}
        [void](Invoke-PublicCiGit $git @('remote','add','origin','https://github.com/fi8Git/logicgate-sitefactory.git'))
        [IO.File]::WriteAllText((Join-Path $git 'initial.txt'),'$Format:%H$');[void](Invoke-PublicCiGit $git @('add','initial.txt'));[void](Invoke-PublicCiGit $git @('commit','-qm','Initial fixture'))
        $initial=(Invoke-PublicCiGit $git @('rev-parse','HEAD')) -join ''
        [void](Invoke-PublicCiGit $git @('switch','-qc','feature'))
        [IO.File]::WriteAllText((Join-Path $git 'feature.txt'),'feature');[void](Invoke-PublicCiGit $git @('add','feature.txt'));[void](Invoke-PublicCiGit $git @('commit','-qm','Feature fixture'))
        $feature=(Invoke-PublicCiGit $git @('rev-parse','HEAD')) -join ''
        [void](Invoke-PublicCiGit $git @('switch','-q','main'))
        [IO.File]::WriteAllText((Join-Path $git 'base.txt'),'base');[void](Invoke-PublicCiGit $git @('add','base.txt'));[void](Invoke-PublicCiGit $git @('commit','-qm','Base fixture'))
        $gitBase=(Invoke-PublicCiGit $git @('rev-parse','HEAD')) -join ''
        [void](Invoke-PublicCiGit $git @('merge','--no-ff','-qm','PR fixture','feature'))
        $merge=(Invoke-PublicCiGit $git @('rev-parse','HEAD')) -join ''
        $repository='fi8Git/logicgate-sitefactory'
        $pr=@{repository=@{full_name=$repository};number=42;pull_request=@{base=@{sha=$gitBase;ref='main';repo=@{full_name=$repository}};head=@{sha=$feature}}}
        Check ((Resolve-PublicCiReference $git $merge $repository 'pull_request' $pr 'refs/pull/42/merge' '') -ceq $gitBase) 'PR base and both merge parents verified'
        $push=@{repository=@{full_name=$repository};ref='refs/heads/main';before=$initial;after=$merge;deleted=$false;forced=$false}
        Check ((Resolve-PublicCiReference $git $merge $repository 'push' $push 'refs/heads/main' '') -ceq $initial) 'multi-commit push uses event.before'
        $dispatch=@{repository=@{full_name=$repository};ref='main';inputs=@{base_sha=$gitBase}}
        Check ((Resolve-PublicCiReference $git $merge $repository 'workflow_dispatch' $dispatch 'refs/heads/main' '') -ceq $gitBase) 'manual event requires exact ancestor input'
        [void](Invoke-PublicCiGit $git @('branch','qualification',$merge))
        $dispatch.ref='qualification'
        Check ((Resolve-PublicCiReference $git $merge $repository 'workflow_dispatch' $dispatch 'refs/heads/qualification' '') -ceq $gitBase) 'manual branch uses its verified executed commit and reference'
        [void](Invoke-PublicCiGit $git @('tag','qualification',$merge))
        $dispatch.ref='refs/tags/qualification'
        Check ((Resolve-PublicCiReference $git $merge $repository 'workflow_dispatch' $dispatch 'refs/tags/qualification' '') -ceq $gitBase) 'manual full tag ref matches event'
        $dispatch.ref='main'
        Check ((Resolve-PublicCiReference $git $merge $repository '' $null '' $gitBase) -ceq $gitBase) 'local exact reference accepted'
        Reject {Resolve-PublicCiReference $git $merge $repository '' $null '' ''} 'no implicit local reference' 'SF-CI-BASE'
        foreach($badBase in @($merge,('0'*40),('f'*40),'main')){Reject {Resolve-PublicCiReference $git $merge $repository '' $null '' $badBase} 'self, zero, absent and symbolic base rejected' 'SF-CI-BASE'}
        $bad=Copy-Proof $pr;$bad.pull_request.base.sha=$initial;Reject {Resolve-PublicCiReference $git $merge $repository 'pull_request' $bad 'refs/pull/42/merge' ''} 'PR base must be actual first parent' 'SF-CI-BASE'
        $bad=Copy-Proof $pr;$bad.pull_request.head.sha=$gitBase;Reject {Resolve-PublicCiReference $git $merge $repository 'pull_request' $bad 'refs/pull/42/merge' ''} 'PR head must be actual second parent' 'SF-CI-BASE'
        $bad=Copy-Proof $push;$bad.after=$feature;Reject {Resolve-PublicCiReference $git $merge $repository 'push' $bad 'refs/heads/main' ''} 'wrong executed push SHA rejected' 'SF-CI-BASE'
        $bad=Copy-Proof $dispatch;$bad.inputs.base_sha='main';Reject {Resolve-PublicCiReference $git $merge $repository 'workflow_dispatch' $bad 'refs/heads/main' ''} 'manual moving branch rejected' 'SF-CI-BASE'
        $bad=Copy-Proof $dispatch;$bad.ref='feature';Reject {Resolve-PublicCiReference $git $merge $repository 'workflow_dispatch' $bad 'refs/heads/feature' ''} 'manual ref must resolve to actual executed commit' 'SF-CI-BASE'
        Reject {Resolve-PublicCiReference $git $merge 'foreign/repository' 'push' $push 'refs/heads/main' ''} 'foreign repository rejected' 'SF-CI-BASE'
        [void](Invoke-PublicCiGit $git @('replace',$merge,$feature))
        Check ((Resolve-PublicCiReference $git $merge $repository 'pull_request' $pr 'refs/pull/42/merge' '') -ceq $gitBase) 'local replacement refs cannot spoof verified commit parents'
        $env:GIT_DIR=Join-Path $temporary 'foreign';$env:GIT_WORK_TREE=$reference;$env:GIT_INDEX_FILE=Join-Path $temporary 'foreign-index';$env:GIT_CONFIG_COUNT='1';$env:GIT_CONFIG_KEY_0='remote.origin.url';$env:GIT_CONFIG_VALUE_0='https://invalid.example/foreign'
        Check (((Invoke-PublicCiGit $git @('rev-parse','HEAD')) -join '') -ceq $merge) 'all ambient Git overrides isolated'
        Check ($env:GIT_CONFIG_COUNT -ceq '1' -and $env:GIT_WORK_TREE -ceq $reference) 'caller Git environment restored'
        Reject {Invoke-PublicCiGit $temporary @('rev-parse','HEAD')} 'requested root must be actual checkout root' 'SF-CI-GIT'
        $compositionCheck=${function:Assert-PublicCiComposition};$sourceSelection=${function:Get-PublicCiSourcePaths}
        try{
            Set-Item Function:Assert-PublicCiComposition {param([string]$Root)}
            Set-Item Function:Get-PublicCiSourcePaths {param([string]$Root) 'initial.txt'}
            $scoped=Join-Path $temporary 'scoped-export'
            Export-PublicCiReference $git $merge $scoped (Join-Path $temporary 'scoped.zip')
            Check ([IO.File]::Exists((Join-Path $scoped 'initial.txt')) -and ![IO.File]::Exists((Join-Path $scoped 'feature.txt')) -and ![IO.File]::Exists((Join-Path $scoped 'base.txt'))) 'reference build receives only the validated source scope'
        }finally{Set-Item Function:Assert-PublicCiComposition $compositionCheck;Set-Item Function:Get-PublicCiSourcePaths $sourceSelection}
        $attributes=Join-Path $git '.git/info/attributes'
        [IO.File]::WriteAllText($attributes,"initial.txt export-ignore`n")
        Reject {Export-PublicCiReference $git $merge (Join-Path $temporary 'ignored-export') (Join-Path $temporary 'ignored.zip')} 'archive attributes cannot hide baseline inputs' 'SF-CI-BASE'
        [IO.File]::WriteAllText($attributes,"initial.txt export-subst`n")
        Reject {Export-PublicCiReference $git $merge (Join-Path $temporary 'substituted-export') (Join-Path $temporary 'substituted.zip')} 'archive substitution cannot alter baseline bytes' 'SF-CI-BASE'
    }finally{
        foreach($item in @(Get-ChildItem Env:GIT_*)){Remove-Item -LiteralPath ('Env:'+$item.Name)}
        foreach($key in $savedGit.Keys){[Environment]::SetEnvironmentVariable($key,$savedGit[$key])}
    }
}finally{
    # git init created these objects here; none is shared or linked to a checkout.
    foreach($file in Get-ChildItem -LiteralPath $temporary -Recurse -Force -File){
        if($file.Attributes -band [IO.FileAttributes]::ReadOnly){$file.Attributes=$file.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly)}
    }
    Remove-PublicCiOwnedDirectory $temporary
}
Check (![IO.Path]::Exists($temporary)) 'all owned Git and declaration fixtures cleaned'
Write-Output ('Offline inventory checks: '+$checks+' Passed; controlled fixture proof only.')
