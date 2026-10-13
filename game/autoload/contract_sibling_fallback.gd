class_name ContractSiblingFallback
extends RefCounted

## When ContractLoader falls back to the repository's sibling contract/ directory
## and how loudly it says so. `isekai/contract_root` ships unset, so in a
## checkout (every editor-binary and headless gdUnit run) the sibling is the
## designed path and not an anomaly; only a build that is not the editor binary
## has reason to be surprised that it can reach one. Split out of ContractLoader,
## like ContractBacklashChecks, because contract_loader.gd sits near the
## max-file-lines ceiling.


## True when the fallback should be loud: a `template` build that found a sibling
## contract/, or any host that is not the editor binary. Pure, so it is testable
## without a template build.
static func warns(is_editor: bool, is_template: bool) -> bool:
	return is_template or not is_editor


static func message(setting: String, sibling_dir: String) -> String:
	return (
		"contract: %s is unset; falling back to the sibling contract directory at %s"
		% [setting, sibling_dir]
	)
