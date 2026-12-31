# 상위 앱과 자식 앱의 단일 소스, 재개 라벨, 실제 기록 설정을 한 단계씩 대조한다.
def old: "https://github.com/bottle-note/environment-variables";
def deploy: "https://github.com/bottle-note/deploy";
def gate: "bottlenote.io/gitops-write";

def one($kind; $namespace; $name):
	map(select(.kind == $kind and .metadata.namespace == $namespace and .metadata.name == $name))
	| if length == 1 then .[0] else error($name + " missing or duplicated") end;

# 이미지 변경은 Git의 overlay에만 기록한다. 빈 옵션과 같은 namespace 지정은 허용한다.
def source_ok($repo; $path; $destination):
	(del(.kustomize) == {repoURL: $repo, targetRevision: "main", path: $path})
	and (.kustomize | . == null or (type == "object"
		and del(.namespace, .images) == {}
		and (.namespace == null or .namespace == "" or .namespace == $destination)
		and (.images == null or .images == [])));

# 다른 환경만 바뀌면 비교 리비전이 앞설 수 있다. 소스와 적용 근거를 확인한다.
def applied($repo; $path; $destination):
	.status as $s
	| $s.sync.status == "Synced" and $s.health.status == "Healthy"
		and $s.operationState.phase == "Succeeded"
		and all($s.sync.comparedTo, $s.operationState.syncResult, $s.history[-1];
			.sources == null and (.source | source_ok($repo; $path; $destination)))
		and all($s.sync.revision, $s.operationState.syncResult.revision, $s.history[-1].revision;
			type == "string" and length > 0);

def application($name; $repo; $path; $destination; $label; $live):
	one("Application"; "bottlenote"; $name)
	| if .spec.project == "bottlenote" and .spec.destination.namespace == $destination
		and .spec.destination.name == null
		and (.spec.destination.server == null or .spec.destination.server == "https://kubernetes.default.svc")
		and .spec.sources == null and .spec.sourceHydrator == null
		and (.spec.source | source_ok($repo; $path; $destination))
		and (if $label == null then ((.metadata.labels // {}) | has(gate) | not)
			else .metadata.labels[gate] == $label end)
	then if $live and (applied($repo; $path; $destination) | not)
		then error($name + " verification incomplete: check comparison, sync result and history")
		else true end
	else error($name + " source, destination or label mismatch") end;

def image($env; $alias; $prefix):
	("bottlenote-" + $alias) as $name
	| ($prefix + "_latest_" + $env) as $tag
	| {
		alias: $alias,
		imageName: ("docker-registry.bottle-note.com/" + $name + ":" + $tag),
		commonUpdateSettings: {
			updateStrategy: "digest", allowTags: ("regexp:^" + $tag + "$"),
			platforms: ["linux/arm64"], forceUpdate: false
		},
		manifestTargets: {kustomize: {name: $name}}
	};

# CRD는 alias를 목록 키로 사용하고 생략한 forceUpdate에 false를 채운다.
def images_ok($env):
	type == "array" and length == 3
	and (map(.commonUpdateSettings |= ({forceUpdate: false} + .)) | sort_by(.alias)) == [
		image($env; "admin-dashboard"; "dashboard"),
		image($env; "api"; "api"),
		image($env; "frontend"; "frontend")
	];

def child($env; $state; $live):
	("bottlenote-" + $env) as $name
	| ("deploy/overlays/" + $env) as $path
	| application($name; (if $state == "old" then old else deploy end); $path; $name;
		(if $state == "active" then $env else null end); $live) as $checked
	| one("ImageUpdater"; "argocd"; $name + "-updater")
	| .spec as $spec
	| $spec.applicationRefs[0] as $ref
	| if $checked and ($spec | del(.applicationRefs, .writeBackConfig)) == {namespace: "bottlenote"}
		and ($spec.applicationRefs | length) == 1
		and ($ref | del(.images)) == {namePattern: $name, labelSelectors: {matchLabels: {(gate): $env}}}
		and ($ref.images | images_ok($env))
		and $spec.writeBackConfig == {
			method: "git",
			gitConfig: {repository: deploy, branch: "main", writeBackTarget: ("kustomization:/" + $path)}
		}
	then true else error($name + " updater mismatch") end;

{
	original: ["old", "old"],
	argocd: ["old", "old"],
	development: ["paused", "old"],
	developmentActive: ["active", "old"],
	production: ["active", "paused"],
	final: ["active", "active"]
}[$stage] as $states
| if $states == null or length != 5 then error("expected a known stage and five objects") else . end
| (if $stage == "original" or $stage == "final" then "deploy/argocd/bottlenote"
	else "deploy/transition/" + $stage end) as $path
| ($ARGS.named.live or any(.[]; .kind == "Application" and
	(.status.sync.comparedTo or .status.operationState or .status.history))) as $live
| application("bottlenote-argocd-config"; (if $stage == "original" then old else deploy end);
	$path; "bottlenote"; null; $live)
	and child("development"; $states[0]; $live)
	and child("production"; $states[1]; $live)
