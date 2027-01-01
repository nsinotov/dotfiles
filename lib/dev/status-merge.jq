# ===========================================
# The new cache of `dev status`: what GitHub has answered, and what stays of the old one
# ===========================================
# A pure function, as lib/dev/status.jq, and checked by test/dev-status.sh too. Runs on jq 1.6.
# GitHub may answer a part of a question: then what came is taken, and what is missing stays as
# it was. Only an address that it says is gone (NOT_FOUND, or null without an error) is empty.
#
# Input: {version, now, wanted: {urls, branches}, old: the cache or null,
#   answers: {<part>: {pages: [<answer>...], false when there was nothing to ask, error: what gh said}}}
# Output: the cache as lib/dev/status-github.sh describes it, or a text, the reason why there is
# nothing new

def low: ascii_downcase;
def gone: .type == "NOT_FOUND";
# A page that is missing makes a search worthless: what it does not have may be closed or not read
def whole($part): . == false or (type == "array" and length > 0 and all(.[]; .data.viewer.login != null and ($part == "named" or .data.found != null))
  and .[-1].data.found.pageInfo.hasNextPage != true);

# fill($old; $path) — put back what an error at this path has left out. What stands in a list
# may have another place now, so it is found by its address
def fill($old; $path):
  if . == null then $old
  elif ($path | length) == 0 then .
  elif ($path[0] | type) == "number" then .[$path[0]].url as $url
    | if $url == null then . else .[$path[0]] |= fill(([$old[]? | select(.url? == $url)] | first); $path[1:]) end
  else .[$path[0]] |= fill($old[$path[0]]?; $path[1:]) end;
def restore($old; $paths): reduce $paths[] as $path (.; fill($old; $path));

. as $in
| ($in.old.parts // {}) as $before
| ($in.answers | map_values(.pages)) as $pages
| ([$pages | to_entries[] | select(.value != false) | .key]) as $asked
| ([$pages | to_entries[] | .key as $part | select(.value | (try whole($part) catch false) | not) | $part]) as $failed
| if ($failed | length) > 0 and ($failed | length) == ($asked | length) then
    ([$in.answers[$failed[]].error | select(. != "")] | first) // "it did not answer"
  else

([$pages[] | arrays | .[0].data.viewer.login? | select(. != null)] | first // $in.old.login) as $me
| def search($part):
    if ($failed | index([$part])) and $before[$part] != null then $before[$part]
    else [$pages[$part][]? | (.errors // []) as $errors | (.data.found.nodes // []) | to_entries[] | .key as $n | .value
      | select(. != null and . != {}) | .url as $url
      | restore([$before[$part][]? | select(.url == $url)] | first;
          [$errors[] | select((gone | not) and .path[0:3] == ["found", "nodes", $n]) | .path[3:]])] end;

# What was asked by name. An error without a place may be about any of them
(if $pages.named then ($pages.named[0]? // {}) else {} end) as $named
| ($named.data // {}) as $got
| def errors_of($key): [$named.errors[]? | select((gone | not) and ((.path // [$key])[0] == $key)) | .path // []];
  ([$in.wanted.urls | to_entries[] | .value as $url | "u\(.key)" as $key | $before.named[$url] as $known | errors_of($key) as $missing | {key: $url, value:
      (if ($failed | index(["named"])) or ($known.state == "MERGED" and $known.__typename == "PullRequest") then $known
       elif $got[$key].it != null then $got[$key].it | restore($known; [$missing[] | .[2:]])
       elif ($missing | length) > 0 then $known
       else null end)}]) as $urls
# The PR of a branch: an open one, else the newest. Not that of a stranger, whose fork may have a
# branch of the same name, and not one that had ended before the task began
| ([$in.wanted.branches | to_entries[] | .value as $branch | "b\(.key)" as $key | $got[$key].pullRequests as $prs | errors_of($key) as $missing
    | ([$prs.nodes // [] | to_entries[] | .key as $n | .value | select(. != null)
        | select(.isCrossRepository != true or .author.login == $me)
        | select(.state == "OPEN" or $branch.started == null or (.mergedAt // .closedAt // "") >= $branch.started)
        | (.url | low) as $url | restore($before.named[$url]; [$missing[] | select(.[1:4] == ["pullRequests", "nodes", $n]) | .[4:]])]) as $fit
    | (($fit | map(select(.state == "OPEN"))) + $fit | first) as $pr
    | (if $pr then $pr
       elif ($failed | index(["named"])) or ($missing | length) > 0 then $before.named[$before.branches[$branch.key] // ""]
       else null end) as $pr
    | {key: $branch.key, value: $pr, cut: ($pr == null and ($prs.totalCount // 0) > ($prs.nodes // [] | length))}]) as $branches

# What is missing, in words
| ([$pages | to_entries[] | .key as $part | select($failed | index([$part]) | not) | .value | arrays | .[]
    | select(if $part == "named" then any(.errors[]?; gone | not) else any(.errors[]?; gone | not) or any(.data.found.nodes[]?; . == null) end)
    | {part: $part, message: ([.errors[]? | .message // empty] | first)}]) as $partly
| ([ (if ($failed | length) > 0 then "not everything was answered (\($failed | join(", "))): \([$in.answers[$failed[]].error | select(. != "")] | first // "pages are missing")" else empty end),
      (if ($partly | length) > 0 then "some of it was left out (\($partly | map(.part) | unique | join(", "))): \($partly | map(.message // empty) | first // "no reason was given" | .[:200])" else empty end),
      ($branches[] | select(.cut) | "too many PRs have the branch \(.key), so the one of the task may not be found") ] | join("; ")) as $error
| {version: $in.version, login: $me,
   at: (if ($failed | length) > 0 and $in.old.at then $in.old.at else $in.now end),
   error: (if $error == "" then null else $error end),
   parts: {mine: search("mine"), asked: search("asked"), reviewed: search("reviewed"), commented: search("commented"), assigned: search("assigned"),
     named: (($urls | from_entries) + ([$branches[] | select(.value) | {key: (.value.url | low), value}] | from_entries)),
     branches: ($branches | map({key, value: (.value.url // null)}) | from_entries)}}
end
