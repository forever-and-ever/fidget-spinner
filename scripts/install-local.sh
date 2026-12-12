#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="install"
if [[ "${1:-}" == "--uninstall" ]]; then
  MODE="uninstall"
  shift
fi
SKILL_SOURCE_ROOT="${ROOT_DIR}/assets/codex-skills"
SKILLS=()
for skill_file in "${SKILL_SOURCE_ROOT}"/*/SKILL.md; do
  skill_file="${skill_file%/SKILL.md}"
  SKILLS+=("${skill_file##*/}")
done
SYSTEMD_TEMPLATE_ROOT="${ROOT_DIR}/assets/systemd"
LOCAL_ROOT="${1:-$HOME/.local}"
SKILL_DEST_ROOT="${2:-$HOME/.codex/skills}"
LOCAL_BIN_DIR="${LOCAL_ROOT}/bin"
XDG_CONFIG_ROOT="${XDG_CONFIG_HOME:-}"
if [[ -z "${XDG_CONFIG_ROOT}" || "${XDG_CONFIG_ROOT}" != /* ]]; then
  XDG_CONFIG_ROOT="${HOME}/.config"
fi
SYSTEMD_USER_DIR="${XDG_CONFIG_ROOT}/systemd/user"
UI_SERVICE_NAME="${FIDGET_SPINNER_UI_SERVICE_NAME:-fidget-spinner-ui.service}"
XDG_DATA_ROOT="${XDG_DATA_HOME:-}"
[[ "${XDG_DATA_ROOT}" == /* ]] || XDG_DATA_ROOT="${HOME}/.local/share"
FRAGMENT="${XDG_CONFIG_ROOT}/bestiary/services.d/fidget-spinner.toml"
ICON="${XDG_DATA_ROOT}/bestiary/icons/fidget-spinner.svg"
FRAGMENT_SOURCE="${ROOT_DIR}/assets/bestiary/fidget-spinner.toml"
ICON_SOURCE="${ROOT_DIR}/crates/fidget-spinner/src/ui/favicon.svg"
UI_BIND="${FIDGET_SPINNER_UI_BIND:-127.0.0.1:8913}"
INSTALL_SYSTEMD="${FIDGET_SPINNER_INSTALL_SYSTEMD:-1}"
OWNERSHIP_MARKER="managed by fidget-spinner installer"
SKILL_MARKER_NAME=".fidget-spinner-owned"
BINARY_MARKER="${LOCAL_BIN_DIR}/.fidget-spinner.eternalist-owned"

for path in "${HOME}" "${LOCAL_ROOT}" "${SKILL_DEST_ROOT}" "${SYSTEMD_USER_DIR}"; do
  if [[ "${path}" != /* ]]; then
    printf 'installation paths must be absolute: %s\n' "${path}" >&2
    exit 1
  fi
done
if [[ ! "${UI_SERVICE_NAME}" =~ ^[A-Za-z0-9_][A-Za-z0-9:_.@-]*\.service$ ]]; then
  printf 'invalid systemd service name: %s\n' "${UI_SERVICE_NAME}" >&2
  exit 1
fi
if [[ "${MODE}" == "install" && "${INSTALL_SYSTEMD}" != 0 ]]; then
  if [[ ! "${UI_BIND}" =~ ^(127\.0\.0\.1|\[::1\]):[1-9][0-9]{0,4}$ ]] || (( ${UI_BIND##*:} > 65535 )); then
    printf 'the installed navigator needs a fixed loopback port: %s\n' "${UI_BIND}" >&2
    exit 1
  fi
fi

escape_sed_replacement() {
  printf '%s' "$1" | sed -e 's/[\\|&]/\\&/g'
}

escape_systemd_value() {
  if [[ "$1" == *$'\n'* || "$1" == *$'\r'* ]]; then
    printf 'systemd values cannot contain newlines\n' >&2
    return 1
  fi
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/%/%%/g'
}

owned_marker() {
  local marker="$1"
  [[ -f "${marker}" && ! -L "${marker}" ]] \
    && [[ "$(<"${marker}")" == "${OWNERSHIP_MARKER}" ]]
}

marked() {
  [[ -f "$1" && ! -L "$1" ]] && head -n 1 "$1" | grep -Fqx -- "$2"
}

owned_service() {
  marked "$1" "# ${OWNERSHIP_MARKER}"
}

# Adopt only byte-identical hand-installed assets, never symlinks.
replaceable_asset() {
  local path="$1" source="$2" marker="$3"
  [[ ! -L "${path}" ]] || return 1
  [[ -e "${path}" ]] || return 0
  marked "${path}" "${marker}" || { [[ -f "${path}" ]] && cmp -s "${source}" "${path}"; }
}

render_asset() {
  printf '%s\n' "$2" || return 1
  if [[ "$1" == "${FRAGMENT_SOURCE}" ]]; then
    sed -e "s|localhost:8913|${UI_BIND/#127.0.0.1:/localhost:}|" \
      -e "s|fidget-spinner-ui\.service|${UI_SERVICE_NAME}|" "$1"
  else
    cat "$1"
  fi
}

registry_asset() {
  local path="$1" source="$2" marker="$3" staged
  if [[ "${MODE}" == uninstall ]]; then
    if marked "${path}" "${marker}"; then
      rm -f -- "${path}"
    fi
    return
  fi
  if ! replaceable_asset "${path}" "${source}" "${marker}"; then
    printf 'refusing to replace unowned registry asset: %s\n' "${path}" >&2
    return 1
  fi
  [[ "$4" == publish ]] || return 0
  mkdir -p "${path%/*}"
  staged="$(mktemp "${path}.XXXXXX")"
  if ! render_asset "${source}" "${marker}" > "${staged}" \
    || ! chmod 0644 "${staged}" || ! mv -fT "${staged}" "${path}"; then
    rm -f -- "${staged}"
    return 1
  fi
}

registry() {
  registry_asset "${ICON}" "${ICON_SOURCE}" "<!-- ${OWNERSHIP_MARKER} -->" "$1"
  registry_asset "${FRAGMENT}" "${FRAGMENT_SOURCE}" "# ${OWNERSHIP_MARKER}" "$1"
  if [[ "$1" == publish ]] && command -v bestiary >/dev/null 2>&1; then
    XDG_CONFIG_HOME="${XDG_CONFIG_ROOT}" XDG_DATA_HOME="${XDG_DATA_ROOT}" bestiary check
  fi
}

legacy_owned_skill() {
  local source_dir="$1"
  local dest_dir="$2"
  local -a entries=()
  [[ -d "${dest_dir}" && ! -L "${dest_dir}" ]] || return 1
  mapfile -d '' entries < <(find "${dest_dir}" -mindepth 1 -maxdepth 1 -print0)
  [[ "${#entries[@]}" == 1 && "${entries[0]}" == "${dest_dir}/SKILL.md" ]] \
    && [[ -f "${dest_dir}/SKILL.md" && ! -L "${dest_dir}/SKILL.md" ]] \
    && cmp -s "${source_dir}/SKILL.md" "${dest_dir}/SKILL.md"
}

install_skill() {
  local name="$1"
  local source_dir="${SKILL_SOURCE_ROOT}/${name}"
  local dest_dir="${SKILL_DEST_ROOT}/${name}"
  local marker="${dest_dir}/${SKILL_MARKER_NAME}"
  mkdir -p "${SKILL_DEST_ROOT}"
  if [[ -e "${dest_dir}" || -L "${dest_dir}" ]]; then
    if [[ -L "${dest_dir}" && "$(readlink "${dest_dir}")" == "${source_dir}" ]]; then
      rm -f "${dest_dir}"
      mkdir "${dest_dir}"
    elif [[ -L "${dest_dir}" || ! -d "${dest_dir}" ]] \
      || { ! owned_marker "${marker}" && ! legacy_owned_skill "${source_dir}" "${dest_dir}"; }; then
      printf 'refusing to replace unowned skill path: %s\n' "${dest_dir}" >&2
      return 1
    fi
  else
    mkdir "${dest_dir}"
  fi
  if [[ -L "${dest_dir}/SKILL.md" ]]; then
    printf 'refusing to follow skill-file symlink: %s\n' "${dest_dir}/SKILL.md" >&2
    return 1
  fi
  printf '%s\n' "${OWNERSHIP_MARKER}" > "${marker}"
  chmod 0644 "${marker}"
  install -m 0644 "${source_dir}/SKILL.md" "${dest_dir}/SKILL.md"
  printf 'installed skill: %s\n' "${dest_dir}"
}

uninstall_skill() {
  local name="$1"
  local source_dir="${SKILL_SOURCE_ROOT}/${name}"
  local dest_dir="${SKILL_DEST_ROOT}/${name}"
  if [[ -L "${dest_dir}" && "$(readlink "${dest_dir}")" == "${source_dir}" ]]; then
    rm -f "${dest_dir}"
    printf 'removed legacy skill symlink: %s\n' "${dest_dir}"
  elif [[ ! -L "${dest_dir}" && -d "${dest_dir}" ]] && owned_marker "${dest_dir}/${SKILL_MARKER_NAME}"; then
    rm -f "${dest_dir}/${SKILL_MARKER_NAME}"
    if [[ -f "${dest_dir}/SKILL.md" && ! -L "${dest_dir}/SKILL.md" ]]; then
      rm -f "${dest_dir}/SKILL.md"
    fi
    if rmdir "${dest_dir}" 2>/dev/null; then
      printf 'removed skill: %s\n' "${dest_dir}"
    else
      printf 'preserved non-installer contents under skill path: %s\n' "${dest_dir}" >&2
    fi
  elif [[ -e "${dest_dir}" || -L "${dest_dir}" ]]; then
    printf 'preserved unowned skill path: %s\n' "${dest_dir}" >&2
  fi
}

retire_unshipped_skills() {
  local marker name
  for marker in "${SKILL_DEST_ROOT}"/*/"${SKILL_MARKER_NAME}"; do
    name="${marker%/*}"
    name="${name##*/}"
    if [[ -e "${marker}" && ! -f "${SKILL_SOURCE_ROOT}/${name}/SKILL.md" ]]; then
      uninstall_skill "${name}"
    fi
  done
}

preflight_binary() {
  local binary="${LOCAL_BIN_DIR}/fidget-spinner"
  if [[ -L "${binary}" || ( -e "${binary}" && ! -f "${binary}" ) ]]; then
    printf 'refusing non-regular binary path: %s\n' "${binary}" >&2
    return 1
  fi
  if [[ -e "${binary}" || -e "${BINARY_MARKER}" || -L "${BINARY_MARKER}" ]] \
    && ! owned_marker "${BINARY_MARKER}"; then
    printf 'refusing unowned binary or marker: %s\n' "${binary}" >&2
    return 1
  fi
}

install_binary() {
  local binary="${LOCAL_BIN_DIR}/fidget-spinner" staged_binary
  preflight_binary
  staged_binary="$(mktemp "${LOCAL_BIN_DIR}/.fidget-spinner.XXXXXX")"
  if ! install -m 0755 \
    "${CARGO_TARGET_DIR}/release/fidget-spinner" \
    "${staged_binary}"; then
    rm -f "${staged_binary}"
    return 1
  fi
  if ! mv -fT "${staged_binary}" "${binary}"; then
    rm -f "${staged_binary}"
    return 1
  fi
  printf '%s\n' "${OWNERSHIP_MARKER}" > "${BINARY_MARKER}"
  chmod 0644 "${BINARY_MARKER}"
  printf 'installed binary: %s\n' "${binary}"
}

uninstall_binary() {
  local binary="${LOCAL_BIN_DIR}/fidget-spinner"
  if owned_marker "${BINARY_MARKER}" && [[ ! -L "${binary}" ]]; then
    rm -f "${binary}" "${BINARY_MARKER}"
    printf 'removed binary: %s\n' "${binary}"
  elif [[ -e "${binary}" || -L "${binary}" || -e "${BINARY_MARKER}" || -L "${BINARY_MARKER}" ]]; then
    printf 'preserved unowned binary path: %s\n' "${binary}" >&2
  fi
}

preflight_install() {
  preflight_binary
  local name source_dir dest_dir
  for name in "${SKILLS[@]}"; do
    source_dir="${SKILL_SOURCE_ROOT}/${name}"
    dest_dir="${SKILL_DEST_ROOT}/${name}"
    if [[ -L "${dest_dir}" && "$(readlink "${dest_dir}")" == "${source_dir}" ]]; then
      continue
    fi
    if [[ -e "${dest_dir}" || -L "${dest_dir}" ]]; then
      if [[ -L "${dest_dir}" || ! -d "${dest_dir}" ]] \
        || { ! owned_marker "${dest_dir}/${SKILL_MARKER_NAME}" \
          && ! legacy_owned_skill "${source_dir}" "${dest_dir}"; }; then
        printf 'refusing to replace unowned skill path: %s\n' "${dest_dir}" >&2
        return 1
      fi
      if [[ -L "${dest_dir}/SKILL.md" ]]; then
        printf 'refusing to follow skill-file symlink: %s\n' "${dest_dir}/SKILL.md" >&2
        return 1
      fi
    fi
  done

  if [[ "${INSTALL_SYSTEMD}" != "0" ]] && command -v systemctl >/dev/null 2>&1; then
    registry preflight
    local service_path="${SYSTEMD_USER_DIR}/${UI_SERVICE_NAME}"
    if [[ -e "${service_path}" || -L "${service_path}" ]] && ! owned_service "${service_path}"; then
      printf 'refusing to replace unowned service: %s\n' "${service_path}" >&2
      return 1
    fi
  fi
}

install_ui_service() {
  if [[ "${INSTALL_SYSTEMD}" == "0" ]]; then
    printf 'navigator service install disabled by FIDGET_SPINNER_INSTALL_SYSTEMD=0\n'
    return 0
  fi
  if ! command -v systemctl >/dev/null 2>&1; then
    printf 'systemctl unavailable; skipping navigator service install\n' >&2
    return 0
  fi

  local service_path="${SYSTEMD_USER_DIR}/${UI_SERVICE_NAME}"
  local template_path="${SYSTEMD_TEMPLATE_ROOT}/fidget-spinner-ui.service.in"
  local staging_dir
  local staged_service
  mkdir -p "${SYSTEMD_USER_DIR}"
  if [[ -e "${service_path}" || -L "${service_path}" ]] && ! owned_service "${service_path}"; then
    printf 'refusing to replace unowned service: %s\n' "${service_path}" >&2
    return 1
  fi
  staging_dir="$(mktemp -d "${SYSTEMD_USER_DIR}/.fidget-spinner-unit.XXXXXX")"
  staged_service="${staging_dir}/${UI_SERVICE_NAME}"
  sed \
    -e "s|@HOME@|$(escape_sed_replacement "$(escape_systemd_value "${HOME}")")|g" \
    -e "s|@LOCAL_BIN_DIR@|$(escape_sed_replacement "$(escape_systemd_value "${LOCAL_BIN_DIR}")")|g" \
    -e "s|@UI_BIND@|$(escape_sed_replacement "$(escape_systemd_value "${UI_BIND}")")|g" \
    "${template_path}" > "${staged_service}"
  chmod 0644 "${staged_service}"
  if command -v systemd-analyze >/dev/null 2>&1 \
    && ! systemd-analyze verify "${staged_service}"; then
    rm -f "${staged_service}"
    rmdir "${staging_dir}"
    printf 'refusing invalid generated service: %s\n' "${service_path}" >&2
    return 1
  fi
  mv -fT "${staged_service}" "${service_path}"
  rmdir "${staging_dir}"
  printf 'installed user service: %s\n' "${service_path}"

  if ! systemctl --user daemon-reload; then
    printf 'systemd user manager unavailable; skipping navigator service activation\n' >&2
  else
    if ! systemctl --user is-enabled --quiet "${UI_SERVICE_NAME}"; then
      systemctl --user enable "${UI_SERVICE_NAME}"
    fi
    systemctl --user restart "${UI_SERVICE_NAME}"
  fi
  registry publish
}

uninstall_local() {
  local service_path="${SYSTEMD_USER_DIR}/${UI_SERVICE_NAME}"
  if [[ "${INSTALL_SYSTEMD}" != "0" ]]; then
    if owned_service "${service_path}"; then
      if command -v systemctl >/dev/null 2>&1; then
        systemctl --user disable --now "${UI_SERVICE_NAME}"
      fi
      rm -f "${service_path}"
      if command -v systemctl >/dev/null 2>&1; then
        systemctl --user daemon-reload
      fi
    fi
    registry publish
  fi
  uninstall_binary
  local name
  for name in "${SKILLS[@]}"; do
    uninstall_skill "${name}"
  done
  retire_unshipped_skills
  printf 'removed Fidget Spinner programs; ledger state under the XDG state root was preserved\n'
}

if [[ "${MODE}" == "uninstall" ]]; then
  uninstall_local
  exit 0
fi

preflight_install

command -v jq >/dev/null || {
  printf 'jq is required to resolve the configured Cargo target directory\n' >&2
  exit 1
}

CARGO_TARGET_DIR="$(
  cargo metadata --format-version 1 --no-deps --manifest-path "${ROOT_DIR}/Cargo.toml" |
    jq -er '.target_directory'
)"

mkdir -p "${LOCAL_BIN_DIR}"

cargo build --locked --release -p fidget-spinner --manifest-path "${ROOT_DIR}/Cargo.toml"
"${CARGO_TARGET_DIR}/release/fidget-spinner" ui serve --bind "${UI_BIND}" --help >/dev/null
install_binary
for name in "${SKILLS[@]}"; do
  install_skill "${name}"
done
retire_unshipped_skills
install_ui_service

printf 'mcp command: %s\n' "${LOCAL_BIN_DIR}/fidget-spinner mcp serve"
