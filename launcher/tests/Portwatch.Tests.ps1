# tests/Portwatch.Tests.ps1: PortWatch VI community race ranking, DMCA filtering, and vodka highlight.

$sample = @'
{
  "updated": "2026-12-18",
  "builds": {
    "vodka": {
      "name": "vodka",
      "repo": "skuza-oss/vodka",
      "status": "testing",
      "testers": 120,
      "withEvidence": 95,
      "lab": { "score": 88.5, "reached": "open-world", "fps": "60+" }
    },
    "other-a": {
      "name": "OtherA",
      "repo": "org/other-a",
      "status": "testing",
      "testers": 40,
      "withEvidence": 22,
      "lab": { "score": 91.0, "reached": "missions" }
    },
    "too-few": {
      "name": "TooFewEvidence",
      "repo": "org/too-few",
      "status": "testing",
      "testers": 5,
      "withEvidence": 9,
      "lab": { "score": 99.0, "reached": "open-world" }
    },
    "dmca-retired": {
      "name": "Retired",
      "repo": "trustno1-coder/VIctory-NVIDIA",
      "status": "testing",
      "testers": 200,
      "withEvidence": 150,
      "lab": { "score": 95.0, "reached": "open-world" }
    }
  }
}
'@

$rep = ConvertFrom-PortwatchCommunityJson $sample
Assert-Equal "2026-12-18" $rep.UpdatedAt "updated date preserved"
Assert-Equal 2 $rep.Race.Count "DMCA-retired and <10 evidence builds excluded"
Assert-Equal "OtherA" $rep.Leader.Name "highest score leads the race"
Assert-Equal 1 $rep.Race[0].Rank "rank 1 assigned"
Assert-Equal 2 $rep.Race[1].Rank "rank 2 assigned"
Assert-True $rep.Race[1].IsVodka "skuza-oss/vodka highlighted as Rebar upstream"
Assert-False $rep.Race[0].IsVodka "other build not flagged as vodka"
Assert-Equal 89.8 $rep.Top3Average "top-3 average calculated cleanly"
Assert-Equal "https://portwatch-vi.xyz/lab/#report/vodka" $rep.Race[1].ReportUrl "report URL built cleanly"
