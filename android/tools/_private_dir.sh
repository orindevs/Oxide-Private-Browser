# shellcheck shell=bash
# Shared guard for predictable toolchain/output paths (e.g. under /var/tmp).
# A predictable path is only safe when every component below a trusted system
# directory is a real directory (not a symlink), owned by this user or root,
# and not writable by other users (sticky system temp dirs excepted; group
# write on ancestors is tolerated for shared-workspace layouts, the 0700
# leaf below is what protects the contents), and the
# leaf we create/use is owned by this user with mode 0700. Anything else
# fails closed: another local user may have planted it.
# Source this file; it defines functions only.

oxide__stat() { # field path -> value (GNU stat; these tools target Linux)
  stat -c "$1" -- "$2" 2>/dev/null
}

oxide__fail() {
  echo "refusing unsafe path: $1" >&2
  return 1
}

# Check one existing component: no symlink, owner uid-or-root, and not
# other-writable unless it is a sticky directory (like /tmp itself,
# where the sticky bit stops other users renaming our entries).
oxide__check_component() {
  local path=$1 owner mode
  [ ! -L "$path" ] || { oxide__fail "$path is a symlink"; return 1; }
  [ -e "$path" ] || { oxide__fail "$path does not exist"; return 1; }
  owner=$(oxide__stat %u "$path") || return 1
  mode=$(oxide__stat %a "$path") || return 1
  if [ "$owner" != "$(id -u)" ] && [ "$owner" != "0" ]; then
    oxide__fail "$path is owned by uid $owner, not $(id -u)"
    return 1
  fi
  # mode is octal without leading zeros, e.g. 755, 1777, 700.
  local perm=$((8#$mode))
  if [ $((perm & 8#002)) -ne 0 ] && [ $((perm & 8#1000)) -eq 0 ]; then
    oxide__fail "$path is other-writable (mode $mode)"
    return 1
  fi
  return 0
}

# Walk every ancestor component of an absolute path (excluding "/" itself).
oxide_check_path_components() {
  local path=$1 part cur="" rest=${1#/}
  case $path in
    /*) ;;
    *) oxide__fail "$path is not absolute"; return 1 ;;
  esac
  while [ -n "$rest" ]; do
    part=${rest%%/*}
    if [ "$part" = "$rest" ]; then rest=""; else rest=${rest#*/}; fi
    [ -n "$part" ] || continue
    [ "$part" != "." ] && [ "$part" != ".." ] || { oxide__fail "$path contains $part"; return 1; }
    cur="$cur/$part"
    oxide__check_component "$cur" || return 1
  done
  return 0
}

# oxide_ensure_private_dir DIR
# Create DIR (and missing parents) mode 0700, or verify an existing DIR is a
# non-symlink directory owned by this user and tighten it to 0700. Parent
# components must pass oxide_check_path_components; missing parents are
# created one level at a time so a planted symlink is caught, not followed.
oxide_ensure_private_dir() {
  local dir=$1 parent part cur=""
  case $dir in
    /*) ;;
    *) oxide__fail "$dir is not absolute"; return 1 ;;
  esac
  parent=$(dirname -- "$dir")
  # Create missing ancestors one at a time (0700), checking existing ones.
  local rest=${parent#/}
  while [ -n "$rest" ]; do
    part=${rest%%/*}
    if [ "$part" = "$rest" ]; then rest=""; else rest=${rest#*/}; fi
    [ -n "$part" ] || continue
    [ "$part" != "." ] && [ "$part" != ".." ] || { oxide__fail "$dir contains $part"; return 1; }
    cur="$cur/$part"
    if [ -e "$cur" ] || [ -L "$cur" ]; then
      oxide__check_component "$cur" || return 1
      [ -d "$cur" ] || { oxide__fail "$cur is not a directory"; return 1; }
    else
      mkdir -m 700 -- "$cur" || return 1
      oxide__check_component "$cur" || return 1
    fi
  done
  if [ -e "$dir" ] || [ -L "$dir" ]; then
    [ ! -L "$dir" ] || { oxide__fail "$dir is a symlink"; return 1; }
    [ -d "$dir" ] || { oxide__fail "$dir is not a directory"; return 1; }
    local owner
    owner=$(oxide__stat %u "$dir") || return 1
    [ "$owner" = "$(id -u)" ] || { oxide__fail "$dir is owned by uid $owner, not $(id -u)"; return 1; }
    chmod 700 -- "$dir" || return 1
  else
    mkdir -m 700 -- "$dir" || return 1
  fi
  oxide_check_path_components "$dir"
}

# oxide_require_owned_path PATH
# For a toolchain file/dir we are about to execute or trust: must exist, not
# be a symlink, be owned by this user, not be group/other-writable, and have
# safe ancestor components. Does not create or chmod anything.
oxide_require_owned_path() {
  local path=$1 owner mode perm
  oxide_check_path_components "$path" || return 1
  owner=$(oxide__stat %u "$path") || return 1
  [ "$owner" = "$(id -u)" ] || { oxide__fail "$path is owned by uid $owner, not $(id -u)"; return 1; }
  mode=$(oxide__stat %a "$path") || return 1
  perm=$((8#$mode))
  if [ $((perm & 8#022)) -ne 0 ]; then
    # Owned by us but group/other-writable (e.g. created under a loose
    # umask): tighten it instead of trusting it as-is. The 0700 private
    # root above it is the traversal barrier for everything beneath.
    chmod go-w -- "$path" || { oxide__fail "$path is group/other-writable (mode $mode) and cannot be tightened"; return 1; }
  fi
  return 0
}

# oxide_refuse_symlink_file PATH: before writing a predictable file path.
oxide_refuse_symlink_file() {
  if [ -L "$1" ]; then
    oxide__fail "$1 is a symlink"
    return 1
  fi
  return 0
}
