#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Selection-Compatibility.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Resource-Catalog.psm1" -Force

    function Get-TestBody {
        param([string]$Base,[string]$Sku='Developer')
        $caps = @{Sku=$Sku;Collections=@{};PublishedLimits=@{Operation=3;NamedValue=5;Product=2;User=2;Gateway=1}}
        $body = @{serviceIdentity=$Base;resources=@{};relationshipState='COMPLETE';capabilities=$caps;comparison=@{WorkspaceCoverageGap=$true}}
        foreach ($entry in (Get-ApimResourceCatalog).Resources) {
            $body.resources[$entry.ResourceType]=@()
            $caps.Collections[$entry.ResourceType]=@{Count=0;Documented='UNKNOWN'}
        }
        $caps.Collections.Gateway.Documented='SUPPORTED'
        $caps.Collections.ServicePolicy.Documented='SUPPORTED'
        return $body
    }

    function Add-TestFixture {
        param($Body,[string]$Type,[string]$Suffix,$Metadata=@{},$References=@{},$Parent='')
        $base = $Body.serviceIdentity
        $fields = @{}
        foreach ($field in @($Metadata.Keys) + @($References.Keys)) { $fields[$field]='PRESENT' }
        $fields['secret']='MEMORY_ONLY'
        $item = @{
            ArmId=$base+$Suffix; Type=$Type; Metadata=$Metadata; References=$References
            ParentId=if ($null -ne $Parent) {$base+$Parent} else {$null}; FieldAvailability=$fields
        }
        $Body.resources[$Type] += $item
        $Body.capabilities.Collections[$Type].Count++
        return $item
    }

    function Get-TestReview {
        param($Pair,$Items)
        $rows = @(foreach ($item in $Items) {
            $id = $Pair.Target.serviceIdentity + $item.ArmId.Substring($Pair.Source.serviceIdentity.Length)
            $observed = @($Pair.Target.resources.Values | ForEach-Object { $_ } | Where-Object ArmId -eq $id).Count
            [pscustomobject]@{
                SourceId=$item.ArmId;TargetId=$id;Type=$item.Type;Dependencies=@()
                TargetEvidence=if ($observed) {'ID_OCCUPIED'} else {'NOT_OBSERVED'}
            }
        })
        $scope = @{}
        foreach ($role in 'Source','Target') {
            $scope[$role]=@{Children=@();Associations=@();Policies=@();Access=@{Items=@();Collections=@{}}}
        }
        return @{Items=$rows;Issues=@();HasCycle=$false;Scope=$scope}
    }
}

Describe 'Selection compatibility evidence' {
    BeforeEach {
        $script:pair = @{Source=Get-TestBody '/source';Target=Get-TestBody '/target' 'StandardV2'}
    }

    It 'compares only persisted projections and never authorizes reuse' {
        $left = Add-TestFixture -Body $pair.Source -Type Subscription -Suffix '/subscriptions/sub' -Metadata @{'properties.state'='active'} -References @{'properties.ownerId'='/users/u'}
        $right = Add-TestFixture -Body $pair.Target -Type Subscription -Suffix '/subscriptions/sub' -Metadata @{'properties.state'='active'} -References @{'properties.ownerId'='/target/users/u'}
        $review = Get-TestReview $pair @($left)
        $result = Get-ApimCompatibilityReview -Pair $pair -Review $review
        $result.Items[0].Projection | Should -Be PROJECTION_MATCH_UNVERIFIED
        $result.Items[0].ReuseAuthorized | Should -BeFalse
        $result.Items[0].Reasons | Should -Contain TARGET_ID_OCCUPIED
        $result.Summary.ProjectionMatches | Should -Be 1
        $result.Executable | Should -BeFalse
        $right.References['properties.ownerId']='/users/other'
        (Get-ApimCompatibilityReview -Pair $pair -Review $review).Items[0].Projection | Should -Be PROJECTION_DIFFERENT
        $right.References['properties.ownerId']='/users/u'
        $right.Metadata['properties.state']='ACTIVE'
        (Get-ApimCompatibilityReview -Pair $pair -Review $review).Items[0].Projection | Should -Be PROJECTION_DIFFERENT
        $right.Metadata['properties.state']='active'
        $right.FieldAvailability['properties.state']='MISSING'
        (Get-ApimCompatibilityReview -Pair $pair -Review $review).Items[0].Projection | Should -Be PROJECTION_DIFFERENT
        $right.FieldAvailability['properties.state']='PRESENT'
        $right.ParentId='/target/other'
        (Get-ApimCompatibilityReview -Pair $pair -Review $review).Items[0].Projection | Should -Be PROJECTION_DIFFERENT
        $right.ParentId=$null
        (Get-ApimCompatibilityReview -Pair $pair -Review $review).Items[0].Projection | Should -Be PROJECTION_DIFFERENT
        $right.Type='Group'
        (Get-ApimCompatibilityReview -Pair $pair -Review $review).Items[0].Projection | Should -Be TYPE_MISMATCH
    }

    It 'uses additive selected counts rather than all origin resources or an effective quota' {
        $a = Add-TestFixture -Body $pair.Source -Type Product -Suffix '/products/a'
        $null = Add-TestFixture -Body $pair.Source -Type Product -Suffix '/products/unselected'
        $b = Add-TestFixture -Body $pair.Source -Type User -Suffix '/users/b'
        $c = Add-TestFixture -Body $pair.Source -Type Gateway -Suffix '/gateways/c'
        $d = Add-TestFixture -Body $pair.Source -Type NamedValue -Suffix '/namedValues/d' -Metadata @{'properties.displayName'='Demo'}
        $e = Add-TestFixture -Body $pair.Source -Type Group -Suffix '/groups/e'
        $pair.Target.capabilities.Collections.Product.Count=2
        $pair.Target.capabilities.Collections.User.Count=1
        $pair.Target.capabilities.Collections.Gateway.Count=$null
        $pair.Source.capabilities.Collections.Gateway.Count=$null
        $pair.Target.relationshipState='PARTIAL'
        $review = Get-TestReview $pair @($a,$b,$c,$d,$e)
        ($review.Items | Where-Object Type -eq Gateway).TargetEvidence='UNKNOWN'
        $result = Get-ApimCompatibilityReview -Pair $pair -Review $review
        $result.Quotas.Product.SelectedCount | Should -Be 1
        $result.Quotas.Product.AdditiveEstimate | Should -Be 3
        $result.Quotas.Product.State | Should -Be ABOVE
        $result.Quotas.User.State | Should -Be AT
        $result.Quotas.NamedValue.State | Should -Be BELOW
        $result.Quotas.Group.State | Should -Be UNKNOWN
        $result.Quotas.Gateway.AdditiveEstimate | Should -BeNullOrEmpty
        $result.EffectiveQuota | Should -Be UNKNOWN
        $result.Summary.LimitAtOrAbove | Should -Be 2
        ($result.Items | Where-Object Type -eq Gateway).Reasons | Should -Contain TARGET_ID_UNKNOWN
        ($result.Items | Where-Object Type -eq Gateway).Reasons | Should -Contain INCOMPLETE_COLLECTION
        $result.GlobalBlockers | Should -Contain RELATIONSHIPS_INCOMPLETE
    }

    It 'detects potential collisions with different IDs without declaring equivalence' {
        $a = Add-TestFixture -Body $pair.Source -Type Api -Suffix '/apis/a' -Metadata @{'properties.path'='demo';'properties.type'='websocket'}
        $b = Add-TestFixture -Body $pair.Source -Type Api -Suffix '/apis/b' -Metadata @{'properties.path'='DEMO';'properties.type'='grpc'}
        $c = Add-TestFixture -Body $pair.Source -Type NamedValue -Suffix '/namedValues/c'
        $d = Add-TestFixture -Body $pair.Source -Type Operation -Suffix '/apis/a/operations/d' -Metadata @{'properties.method'='GET';'properties.urlTemplate'='/demo'} -Parent '/apis/a'
        $e = Add-TestFixture -Body $pair.Source -Type Api -Suffix '/apis/e' -Metadata @{'properties.path'=''}
        $null = Add-TestFixture -Body $pair.Target -Type Api -Suffix '/apis/x' -Metadata @{'properties.path'='Demo'}
        $null = Add-TestFixture -Body $pair.Target -Type Operation -Suffix '/apis/a/operations/x' -Metadata @{'properties.method'='get';'properties.urlTemplate'='/demo'} -Parent '/apis/a'
        $null = Add-TestFixture -Body $pair.Target -Type Operation -Suffix '/apis/b/operations/y' -Metadata @{'properties.method'='GET';'properties.urlTemplate'='/demo'} -Parent '/apis/b'
        $null = Add-TestFixture -Body $pair.Target -Type Api -Suffix '/apis/y'
        $null = Add-TestFixture -Body $pair.Target -Type Service -Suffix ''
        $null = Add-TestFixture -Body $pair.Target -Type ProductApi -Suffix '/apis/x'
        $result = Get-ApimCompatibilityReview -Pair $pair -Review (Get-TestReview $pair @($a,$b,$c,$d,$e))
        $api = $result.Items | Where-Object SourceId -eq $a.ArmId
        $api.CollisionIds | Should -Be @($b.ArmId,'/target/apis/x')
        $api.TargetFeature | Should -Be SUPPORTED
        $api.Reasons | Should -Contain COLLISION_KEY_UNKNOWN
        $api.Projection | Should -Be NOT_OBSERVED
        ($result.Items | Where-Object SourceId -eq $b.ArmId).TargetFeature | Should -Be UNSUPPORTED
        ($result.Items | Where-Object SourceId -eq $c.ArmId).Reasons | Should -Contain COLLISION_KEY_UNKNOWN
        ($result.Items | Where-Object SourceId -eq $d.ArmId).CollisionIds | Should -Be '/target/apis/a/operations/x'
        ($result.Items | Where-Object SourceId -eq $e.ArmId).CollisionIds | Should -BeNullOrEmpty
        $result.Summary.PotentialCollisions | Should -Be 3
    }

    It 'propagates direct evidence gaps transitively in a cycle-safe manner' {
        $a = Add-TestFixture -Body $pair.Source -Type User -Suffix '/users/a'
        $b = Add-TestFixture -Body $pair.Source -Type User -Suffix '/users/b'
        $c = Add-TestFixture -Body $pair.Source -Type User -Suffix '/users/c'
        $d = Add-TestFixture -Body $pair.Source -Type User -Suffix '/users/d'
        $pair.Target.capabilities.PublishedLimits.User=100
        $pair.Target.comparison.WorkspaceCoverageGap=$false
        $review = Get-TestReview $pair @($a,$b,$c,$d)
        $review.Items[0].Dependencies=@($b.ArmId)
        $review.Items[1].Dependencies=@($c.ArmId)
        $review.Items[2].Dependencies=@($b.ArmId,$d.ArmId)
        $review.HasCycle=$true
        $review.Issues=@(@{From=$c.ArmId})
        $review.Scope.Source.Children=@(
            @{ParentId=$c.ArmId;OutsideClosure=@('/source/child');CollectionState='COMPLETE'},
            @{ParentId='/source/other';OutsideClosure=@();CollectionState='DENIED'},
            @{ParentId=$a.ArmId;OutsideClosure=@();CollectionState='COMPLETE'}
        )
        $review.Scope.Target.Associations=@(
            @{From='/target/users/c';To='/target/other';LinkIds=@();Evidence='INCONSISTENT'},
            @{From='/target/users/a';To=$null;LinkIds=@();Evidence='BOTH_OBSERVED'}
        )
        $review.Scope.Source.Policies=@(@{})
        $review.Scope.Target.Access.Items=@(@{})
        $result = Get-ApimCompatibilityReview -Pair $pair -Review $review
        $result.Summary.DirectBlockers | Should -Be 1
        $result.Summary.DependencyBlocked | Should -Be 3
        $result.GlobalBlockers | Should -Contain DEPENDENCY_CYCLE
        $result.GlobalBlockers | Should -Contain CHILD_SCOPE_GAP
        $result.GlobalBlockers | Should -Contain EFFECTIVE_POLICY_UNKNOWN
        $result.GlobalBlockers | Should -Contain ACCESS_REVIEW_REQUIRED
        ($result.Items | Where-Object SourceId -eq $c.ArmId).Reasons | Should -Contain ASSOCIATION_EVIDENCE_GAP
        ($result.Items | Where-Object SourceId -eq $d.ArmId).DependencyBlockers | Should -BeNullOrEmpty
    }

    It 'recognizes documented unsupported account features and unknown SKU evidence' {
        $a = Add-TestFixture -Body $pair.Source -Type Group -Suffix '/groups/a'
        $pair.Source.capabilities.Sku='Consumption'
        $pair.Target.capabilities.Sku='UNKNOWN'
        $result = Get-ApimCompatibilityReview -Pair $pair -Review (Get-TestReview $pair @($a))
        $result.Items[0].Reasons | Should -Contain EVIDENCE_CONFLICT
        $result.Items[0].TargetFeature | Should -Be UNKNOWN
        $pair.Target.capabilities.Sku='Consumption'
        (Get-ApimCompatibilityReview -Pair $pair -Review (Get-TestReview $pair @($a))).Items[0].TargetFeature | Should -Be UNSUPPORTED
    }

    It 'flags Logger mapping requirements and excludes ApiRelease activation' {
        $logger = Add-TestFixture -Body $pair.Source -Type Logger -Suffix '/loggers/l1'
        $diag = Add-TestFixture -Body $pair.Source -Type ApiDiagnostic -Suffix '/apis/a/diagnostics/azuremonitor' -Parent '/apis/a'
        $svcDiag = Add-TestFixture -Body $pair.Source -Type ServiceDiagnostic -Suffix '/diagnostics/azuremonitor'
        $rel = Add-TestFixture -Body $pair.Source -Type ApiRelease -Suffix '/apis/a/releases/r1' -Parent '/apis/a'
        $policy = Add-TestFixture -Body $pair.Source -Type ApiPolicy -Suffix '/apis/a/policies/policy' -Parent '/apis/a'
        $review = Get-TestReview $pair @($logger,$diag,$svcDiag,$rel,$policy)
        $policyRow = $review.Items | Where-Object SourceId -eq $policy.ArmId
        $policyRow.Dependencies = @($logger.ArmId)
        $result = Get-ApimCompatibilityReview -Pair $pair -Review $review
        foreach ($id in $logger.ArmId,$diag.ArmId,$svcDiag.ArmId,$policy.ArmId) {
            ($result.Items | Where-Object SourceId -eq $id).Reasons | Should -Contain TARGET_LOGGER_MAPPING_REQUIRED
        }
        ($result.Items | Where-Object SourceId -eq $rel.ArmId).Reasons | Should -Contain RELEASE_ACTIVATION_EXCLUDED
    }
}
