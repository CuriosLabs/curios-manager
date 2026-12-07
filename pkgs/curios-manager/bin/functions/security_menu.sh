#!/usr/bin/env bash

#------------- Security menu (U2F/FIDO2 YubiKey setup via pam_u2f + LUKS FIDO2 + Secure Boot)
# - PAM U2F: Requires curios.security.u2f.enable
# - LUKS FIDO2: Requires curios.security.luksFido2.enable (and a LUKS-encrypted system)
# Uses pamu2fcfg for login/sudo (respecting curios.security.u2f.origin + appid) and
# systemd-cryptenroll for disk encryption.

_get_security_enabled() {
  # Check via curios-update as documented (it delegates to nixos-option internally).
  # This is the first verification step for the security/U2F feature.
  curios-update --nixos-option curios.security.enable 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "unknown"
}

_get_u2f_enabled() {
  curios-update --nixos-option curios.security.u2f.enable 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "unknown"
}

_get_u2f_origin() {
  curios-update --nixos-option curios.security.u2f.origin 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "curios"
}

_get_u2f_appid() {
  curios-update --nixos-option curios.security.u2f.appid 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "curios"
}

security_menu() {
  local SECURITY_ENABLED
  SECURITY_ENABLED=$(_get_security_enabled)

  if [[ "$SECURITY_ENABLED" != "true" ]]; then
    echo -e "${YELLOW}CuriOS security module is currently DISABLED on this system.${NC}"
    echo -e "Security menu will not work until enabled."
    echo ""

    if gum confirm "Enable CuriOS security now?"; then
      echo -e "${YELLOW}You will be prompted for your sudo password if needed.${NC}"
      sudo whoami 1>/dev/null # Force prompt for sudo password now
      gum spin --spinner dot --title "Enabling module.." --show-error -- sudo curios-update --update-module curios.security.enable true

      echo ""
      echo -e "${BLUE}Applying system configuration. This can take several minutes...${NC}"
      echo -e "${YELLOW}You will be prompted for your sudo password if needed.${NC}"
      sudo whoami 1>/dev/null # Force prompt for sudo password now
      gum spin --spinner dot --title "Updating system..." --show-error -- sudo curios-update --update

      # Re-check status after the update
      SECURITY_ENABLED=$(_get_security_enabled)
      if [[ "$SECURITY_ENABLED" == "true" ]]; then
        echo -e "${GREEN}✓ CuriOS security is now enabled!${NC}"
      else
        echo -e "${YELLOW}Module was activated but the live status is not yet 'true'. A reboot may be required.${NC}"
      fi
    else
      main_menu
      return
    fi
  fi

  local SECURITY_MENU
  SECURITY_MENU=$(gum choose --height 13 --header "Security - Select an option:" \
    "🔗 Enable Secure Boot with TPM2" \
    "🪪 Enroll TPM2 PIN for full disk decryption" \
    "🔐 Enroll YubiKey for full disk decryption" \
    "🛡️ Enable AppArmor" \
    "🔑 Register primary YubiKey for user login/sudo (PAM)" \
    "󰐕 Add additional YubiKey for user login/sudo (PAM)" \
    " View current PAM/U2F keys file" \
    "󰙨 Test PAM authentication" \
    "🐚 Add SSH key to YubiKey" \
    "📋 List YubiKey SSH/passkeys" \
    "🔓 Disable Secure Boot and TPM2 checks" \
    " Back")

  case $SECURITY_MENU in
  "🔑 Register primary YubiKey for user login/sudo (PAM)")
    _check_u2f_option
    _register_u2f_key "primary"
    security_menu
    ;;
  "󰐕 Add additional YubiKey for user login/sudo (PAM)")
    _check_u2f_option
    _register_u2f_key "additional"
    security_menu
    ;;
  "🔐 Enroll YubiKey for full disk decryption")
    _enroll_luks_fido2
    security_menu
    ;;
  "🪪 Enroll TPM2 PIN for full disk decryption")
    _enroll_luks_tpm2_pin
    security_menu
    ;;
  "🔗 Enable Secure Boot with TPM2")
    _enable_secure_boot
    security_menu
    ;;
  " View current PAM/U2F keys file")
    _view_u2f_keys
    security_menu
    ;;
  "󰙨 Test PAM authentication")
    _test_u2f_auth
    security_menu
    ;;
  "🐚 Add SSH key to YubiKey")
    _generate_ssh_fido2_key
    security_menu
    ;;
  "📋 List YubiKey SSH/passkeys")
    _list_yubikey_credentials
    security_menu
    ;;
  "🛡️ Enable AppArmor")
    _enable_apparmor
    security_menu
    ;;
  "🔓 Disable Secure Boot and TPM2 checks")
    _disable_secure_boot
    security_menu
    ;;
  " Back")
    main_menu
    ;;
  esac
}

_register_u2f_key() {
  local mode="$1" # "primary" or "additional"
  local u2f_dir="$HOME/.config/Yubico"
  local u2f_file="$u2f_dir/u2f_keys"

  mkdir -p "$u2f_dir"

  # Read the system's configured origin and appid (new defaults are "curios")
  local ORIGIN
  local APPID
  ORIGIN=$(_get_u2f_origin)
  APPID=$(_get_u2f_appid)

  if [[ "$mode" == "primary" ]]; then
    if [[ -f "$u2f_file" ]]; then
      echo -e "${YELLOW}Warning:${NC} $u2f_file already exists for user $USER."
      echo -e "Continuing will ${RED}overwrite${NC} the existing primary registration."
      gum confirm "Overwrite existing U2F keys?" --default=false || return
    fi

    echo -e "${BLUE}Registering PRIMARY YubiKey for ${USER}${NC}"
    echo -e "Steps:"
    echo -e "  1. Insert your YubiKey"
    echo -e "  2. When the LED blinks, ${GREEN}touch the button / metal contact${NC}"
    echo -e "  3. The tool will output one line with the new credential"
    echo ""
    if gum confirm "YubiKey inserted and ready?"; then
      # pamu2fcfg prints touch instructions on stderr (visible), credential on stdout
      # We explicitly pass origin and appid so the credential is portable across machines
      if pamu2fcfg -o "$ORIGIN" -i "$APPID" >"$u2f_file"; then
        echo -e "${GREEN}✓ Primary YubiKey successfully registered!${NC}"
        echo ""
        echo -e "${YELLOW}Note:${NC} If you recently enabled the U2F module, run a system update and re-login for PAM changes to apply."
        echo -e "${GREY}You can view the file content from the 'View current U2F keys file' menu option.${NC}"
      else
        echo -e "${RED}Registration failed.${NC}"
        echo -e "Make sure your YubiKey supports FIDO2/U2F (see https://www.yubico.com/products/identifying-your-yubikey/) and try again."
      fi
    fi
  else
    # additional key
    if [[ ! -f "$u2f_file" ]]; then
      echo -e "${RED}No existing $u2f_file found.${NC}"
      echo -e "Register a primary key first."
      return
    fi

    echo -e "${BLUE}Adding ADDITIONAL YubiKey for ${USER}${NC}"
    echo -e "Steps:"
    echo -e "  1. Insert the ${GREEN}additional${NC} YubiKey"
    echo -e "  2. Touch when it blinks"
    echo ""
    if gum confirm "Additional YubiKey inserted and ready?"; then
      if pamu2fcfg -n -o "$ORIGIN" -i "$APPID" >>"$u2f_file"; then
        echo -e "${GREEN}✓ Additional YubiKey registered successfully!${NC}"
        echo ""
        echo -e "${GREY}You can view the file content from the 'View current U2F keys file' menu option.${NC}"
      else
        echo -e "${RED}Failed to register additional key.${NC}"
      fi
    fi
  fi
}

_check_u2f_option() {
  local U2F_ENABLED
  U2F_ENABLED=$(_get_u2f_enabled)

  if [[ "$U2F_ENABLED" != "true" ]]; then
    echo -e "${YELLOW}PAM U2F authentication is currently DISABLED on this system.${NC}"
    echo -e "YubiKey login (for greetd, cosmic-greeter, login and sudo) will not work until enabled."
    echo ""

    if gum confirm "Enable PAM U2F authentication with YubiKey now?"; then
      echo -e "${YELLOW}You will be prompted for your sudo password if needed.${NC}"
      sudo whoami 1>/dev/null # Force prompt for sudo password now
      gum spin --spinner dot --title "Enabling module.." --show-error -- sudo curios-update --update-module curios.security.u2f.enable true
      echo ""
      echo -e "${BLUE}Applying system configuration. This can take several minutes...${NC}"
      echo -e "${YELLOW}You will be prompted for your sudo password if needed.${NC}"
      sudo whoami 1>/dev/null # Force prompt for sudo password now
      gum spin --spinner dot --title "Updating system..." --show-error -- sudo curios-update --update

      # Re-check status after the update
      U2F_ENABLED=$(_get_u2f_enabled)
      if [[ "$U2F_ENABLED" == "true" ]]; then
        echo -e "${GREEN}✓ PAM U2F authentication is now enabled!${NC}"
      else
        echo -e "${YELLOW}Module was activated but the live status is not yet 'true'. A reboot may be required.${NC}"
      fi
      echo -e "${YELLOW}You may need to log out and log back in (or reboot) for the new PAM configuration to take full effect.${NC}"
    else
      security_menu
      return
    fi
  fi

  if ! available pamu2fcfg; then
    echo -e "${RED}pamu2fcfg not found!${NC}"
    echo -e "This usually means ${BLUE}curios.security.u2f.enable${NC} is not active (or system not yet rebuilt)."
    echo -e "Enable the module and run a full system update, then retry."
    security_menu
    return
  fi
}

_view_u2f_keys() {
  local u2f_file="$HOME/.config/Yubico/u2f_keys"

  echo -e "${BLUE}U2F keys configuration for user: ${USER}${NC}"
  echo ""
  if [[ -f "$u2f_file" ]]; then
    cat "$u2f_file"
    echo ""
    echo -e "${GREY}Location: $u2f_file${NC}"
  else
    echo -e "${YELLOW}No U2F keys file found for this user yet.${NC}"
    echo -e "Use the registration options above to create one."
  fi
}

_test_u2f_auth() {
  echo -e "${BLUE}PAM U2F authentication test for ${USER}${NC}"
  echo -e "Note: because U2F is configured as 'sufficient', password authentication remains a working fallback."
  echo -e "If U2F module is enabled and key registered, touching the YubiKey should authenticate without password."
  echo ""

  if ! available pamtester; then
    echo -e "${YELLOW}pamtester is not installed on this system.${NC}"
    echo -e "It is a development/testing helper (present in the curios-manager dev shell)."
    echo -e "You can still test manually:"
    echo -e "  nix-shell -p pamtester --command 'pamtester login $USER authenticate'"
    echo -e "  nix-shell -p pamtester --command 'pamtester sudo $USER authenticate'"
    return
  fi

  echo -e "${YELLOW}--- Testing 'sudo' PAM service ---${NC}"
  pamtester sudo "$USER" authenticate || true
}

#------------- SSH FIDO2 key generation functions

_generate_ssh_fido2_key() {
  echo -e "${BLUE}SSH FIDO2 Key Generation (ed25519-sk)${NC}"
  echo ""

  # TODO: add support for ecdsa384-sk (sk-ecdsa-sha2-nistp384@openssh.com) once
  # OpenSSH 10.7 is available on NixOS. Then check the YubiKey firmware version
  # (via `ykman fido info`) to choose the key type: propose ecdsa384-sk on
  # firmware >= 5.6 (ES384/P-384 support), and fall back to ed25519-sk on older
  # firmware (Ed25519 supported since 5.2).

  # Check if ykman is available
  if ! available ykman; then
    echo -e "${RED}ykman is not installed on this system.${NC}"
    echo -e "This is required to detect the YubiKey."
    return
  fi

  # Check if a YubiKey is inserted
  echo -e "${BLUE}Checking for YubiKey...${NC}"
  local YKMAN_LIST
  YKMAN_LIST=$(ykman list 2>/dev/null || true)

  if [[ -z "$YKMAN_LIST" ]]; then
    echo -e "${YELLOW}No YubiKey detected.${NC}"
    echo -e "Please insert your YubiKey and try again."
    return
  fi

  echo -e "${GREEN}✓ YubiKey detected:${NC}"
  echo "$YKMAN_LIST"
  echo ""

  # Check if a FIDO2 PIN is set on the YubiKey
  local PIN_STATUS
  PIN_STATUS=$(_check_yubikey_fido_pin)

  case "$PIN_STATUS" in
  "set")
    echo -e "${GREEN}✓ FIDO PIN is set on the YubiKey.${NC}"
    echo ""
    ;;
  "not_set")
    echo -e "${YELLOW}This YubiKey does NOT have a FIDO PIN set yet.${NC}"
    echo -e "A PIN is required to use the ${BLUE}-O verify-required${NC} option for SSH key generation."
    echo ""
    if gum confirm "Set a FIDO PIN on the YubiKey now?"; then
      echo -e "${BLUE}Launching PIN setup...${NC}"
      echo -e "${GREY}(You will be asked to set a new PIN for the FIDO application)${NC}"
      echo ""
      ykman fido access change-pin || true
      echo ""
      # Re-check after the user has (hopefully) set a PIN
      PIN_STATUS=$(_check_yubikey_fido_pin)
      if [[ "$PIN_STATUS" == "set" ]]; then
        echo -e "${GREEN}✓ FIDO PIN successfully set.${NC}"
        echo ""
      else
        echo -e "${YELLOW}Could not confirm that a PIN was set. You can try again later with:${NC}"
        echo -e "    ykman fido access change-pin"
        return
      fi
    else
      echo -e "${YELLOW}A FIDO PIN is required for -O verify-required. Aborting.${NC}"
      return
    fi
    ;;
  "unknown")
    echo -e "${YELLOW}Could not determine FIDO PIN status (ykman not available or not a Yubikey device).${NC}"
    echo -e "A PIN is required to use this option."
    echo ""
    echo -e "You can set a FIDO PIN with: ${BLUE}ykman fido access change-pin${NC}"
    return
    ;;
  esac

  # Ask user for the key name (comment)
  local KEY_NAME
  KEY_NAME=$(gum input --placeholder "my-key" --prompt "Enter a name for the SSH key (used as comment): ")

  if [[ -z "$KEY_NAME" ]]; then
    echo -e "${YELLOW}No key name provided. Aborting.${NC}"
    return
  fi

  echo ""
  echo -e "${BLUE}Generating SSH FIDO2 key...${NC}"
  echo -e "  Type: ${GREEN}ed25519-sk${NC}"
  echo -e "  Comment: ${GREEN}$KEY_NAME${NC}"
  echo -e "  Application: ${GREEN}ssh:${KEY_NAME}${NC}"
  echo ""
  echo -e "${YELLOW}When prompted, enter your YubiKey PIN and touch the device when it blinks.${NC}"
  echo ""

  local SSH_DIR="$HOME/.ssh"
  mkdir -p "$SSH_DIR"

  local KEY_FILE="$SSH_DIR/id_ed25519_sk_${KEY_NAME}"

  if [[ -f "$KEY_FILE" ]]; then
    echo -e "${YELLOW}Warning:${NC} A key file already exists at $KEY_FILE"
    if ! gum confirm "Overwrite existing key file?" --default=false; then
      echo -e "${YELLOW}Key generation cancelled.${NC}"
      return
    fi
  fi

  if ssh-keygen -t ed25519-sk -O verify-required -O resident -O application="ssh:${KEY_NAME}" -C "$KEY_NAME" -f "$KEY_FILE"; then
    echo ""
    echo -e "${GREEN}✓ SSH FIDO2 key successfully generated!${NC}"
    echo ""
    echo -e "Key file: ${BLUE}$KEY_FILE${NC}"
    echo -e "Public key: ${BLUE}${KEY_FILE}.pub${NC}"
    echo ""
    echo -e "${YELLOW}Notes:${NC}"
    echo -e "  • The private key is stored on the YubiKey (resident key)."
    echo -e "  • The local key file is a handle that references the YubiKey."
    echo -e "  • You can use the key with: ${BLUE}ssh -i $KEY_FILE user@host${NC}"
    echo -e "  • To use the key on another machine, you can download it with: ${BLUE}cd ~/.ssh/ && ssh-keygen -K${NC}"
    echo ""
  else
    echo ""
    echo -e "${RED}Key generation failed.${NC}"
    echo -e "Make sure your YubiKey supports FIDO2 and try again."
  fi
}

_list_yubikey_credentials() {
  echo -e "${BLUE}List YubiKey SSH/passkeys (FIDO2 resident credentials)${NC}"
  echo ""

  # Check if ykman is available
  if ! available ykman; then
    echo -e "${RED}ykman is not installed on this system.${NC}"
    echo -e "This is required to detect the YubiKey and list credentials."
    return
  fi

  # Check if a YubiKey is inserted
  echo -e "${BLUE}Checking for YubiKey...${NC}"
  local YKMAN_LIST
  YKMAN_LIST=$(ykman list 2>/dev/null || true)

  if [[ -z "$YKMAN_LIST" ]]; then
    echo -e "${YELLOW}No YubiKey detected.${NC}"
    echo -e "Please insert your YubiKey and try again."
    return
  fi

  echo -e "${GREEN}✓ YubiKey detected:${NC}"
  echo "$YKMAN_LIST"
  echo ""

  echo -e "${BLUE}FIDO2 resident credentials on the YubiKey:${NC}"
  echo ""
  if ykman fido credentials list; then
    echo ""
    echo -e "${GREY}These credentials are stored on the YubiKey and can be used as SSH keys.${NC}"
    echo -e "You can download them with: ${BLUE}cd ~/.ssh/ && ssh-keygen -K${NC}"
  else
    echo ""
    echo -e "${RED}Failed to list credentials.${NC}"
    echo -e "Make sure your YubiKey supports FIDO2 and try again."
  fi
}

#------------- LUKS FIDO2 enrollment functions

_get_luks_enabled() {
  curios-update --nixos-option curios.filesystems.luks.enable 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "unknown"
}

_get_luks_fido2_enabled() {
  curios-update --nixos-option curios.security.luksFido2.enable 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "unknown"
}

_count_luks_keyslots() {
  local device="/dev/disk/by-label/curiosystem"
  if [[ ! -e "$device" ]]; then
    echo 0
    return
  fi

  # --dump-json-metadata gives structured output; jq counts real keyslots.
  # This requires root because reading the LUKS header is privileged.
  local count
  if ! count=$(sudo cryptsetup --dump-json-metadata luksDump "$device" 2>/dev/null | jq '.keyslots | length' 2>/dev/null); then
    # User probably cancelled sudo, device is inaccessible, or jq failed
    echo 0
    return
  fi

  # Ensure we output a clean integer
  echo "$count" | tr -d '[:space:]'
}

# Check if the currently inserted YubiKey has a FIDO2 PIN set.
# Works with ykman 5.x text output (JSON output not available on all versions).
_check_yubikey_fido_pin() {
  if ! available ykman; then
    echo "unknown"
    return
  fi

  local output
  output=$(ykman fido info 2>/dev/null)

  if [[ -z "$output" ]]; then
    echo "unknown"
    return
  fi

  # In ykman 5.x, when a PIN is set it shows "PIN: X attempt(s) remaining"
  # When no PIN is set it usually shows "PIN: disabled"
  if echo "$output" | grep -q "PIN:.*attempt"; then
    echo "set"
  elif echo "$output" | grep -qi "PIN:.*disabled"; then
    echo "not_set"
  else
    echo "unknown"
  fi
}

_enroll_luks_fido2() {
  echo -e "${BLUE}LUKS FIDO2 YubiKey Enrollment${NC}"
  echo ""

  local LUKS_ENABLED
  LUKS_ENABLED=$(_get_luks_enabled)

  if [[ "$LUKS_ENABLED" != "true" ]]; then
    echo -e "${YELLOW}This system does not appear to use CuriOS LUKS encryption.${NC}"
    echo -e "LUKS FIDO2 enrollment only makes sense on systems installed with full disk encryption."
    return
  fi

  if ! available systemd-cryptenroll; then
    echo -e "${RED}systemd-cryptenroll not found.${NC}"
    echo -e "This tool is required for FIDO2 LUKS enrollment."
    return
  fi

  # Check for FIDO2 device presence (user request)
  echo -e "${BLUE}Checking for FIDO2-compatible security key...${NC}"
  local FIDO2_LIST
  FIDO2_LIST=$(systemd-cryptenroll --fido2-device=list 2>/dev/null || true)

  if [[ -z "$FIDO2_LIST" ]]; then
    echo -e "${YELLOW}No FIDO2 device detected.${NC}"
    echo ""
    echo -e "Please insert your YubiKey (or other FIDO2 security key) and press any key to retry detection."
    read -n 1 -s -r -p ""
    echo ""
    FIDO2_LIST=$(systemd-cryptenroll --fido2-device=list 2>/dev/null || true)
    if [[ -z "$FIDO2_LIST" ]]; then
      echo -e "${RED}Still no FIDO2 device found.${NC}"
      echo -e "Make sure your key supports FIDO2 + the hmac-secret extension (most YubiKey 5 and newer)."
      return
    fi
  fi

  echo -e "${GREEN}FIDO2 device detected:${NC}"
  echo "$FIDO2_LIST"
  echo ""

  # --- Check FIDO2 PIN status (important for LUKS enrollment) ---
  local PIN_STATUS
  PIN_STATUS=$(_check_yubikey_fido_pin)

  case "$PIN_STATUS" in
  "set")
    echo -e "${GREEN}✓ This YubiKey already has a FIDO PIN set.${NC}"
    echo ""
    ;;
  "not_set")
    echo -e "${YELLOW}This YubiKey does NOT have a FIDO PIN set yet.${NC}"
    echo -e "A PIN is required if you want to use it during enrollment."
    echo ""
    if gum confirm "Set a FIDO PIN on the YubiKey now?"; then
      echo -e "${BLUE}Launching PIN setup...${NC}"
      echo -e "${GREY}(You will be asked to set a new PIN for the FIDO application)${NC}"
      echo ""
      ykman fido access change-pin || true
      echo ""
      # Re-check after the user has (hopefully) set a PIN
      PIN_STATUS=$(_check_yubikey_fido_pin)
      if [[ "$PIN_STATUS" == "set" ]]; then
        echo -e "${GREEN}✓ FIDO PIN successfully set.${NC}"
      else
        echo -e "${YELLOW}Could not confirm that a PIN was set. You can try again later with:${NC}"
        echo -e "    ykman fido access change-pin"
        return
      fi
    else
      echo -e "${GREY}Skipping PIN setup. You can set it with: ${BLUE}ykman fido access change-pin${NC} or the Yubico authenticator app.${NC}"
      return
    fi
    ;;
  "unknown")
    echo -e "${GREY}Could not determine FIDO PIN status (ykman not available or not a Yubikey device).${NC}"
    echo ""
    ;;
  esac
  # --- End of PIN check ---

  # Check current LUKS FIDO2 module status
  local LUKS_FIDO2_ENABLED
  LUKS_FIDO2_ENABLED=$(_get_luks_fido2_enabled)

  if [[ "$LUKS_FIDO2_ENABLED" != "true" ]]; then
    echo -e "${YELLOW}The curios.security.luksFido2.enable module is currently DISABLED.${NC}"
    echo -e "Without it, the initrd will not attempt FIDO2 unlock at boot even if a key is enrolled."
    echo ""
    if gum confirm "Enable the LUKS FIDO2 module now?"; then
      echo -e "${BLUE}Enabling curios.security.luksFido2.enable...${NC}"
      sudo whoami 1>/dev/null # Force prompt for sudo password now
      gum spin --spinner dot --title "Enabling module..." --show-error -- sudo curios-update --update-module curios.security.luksFido2.enable true
      echo ""
      echo -e "${BLUE}Applying system configuration...${NC}"
      sudo whoami 1>/dev/null # Force prompt for sudo password now
      gum spin --spinner dot --title "Updating system..." --show-error -- sudo curios-update --update
      echo -e "${GREEN}Module enabled.${NC}"
      echo ""
    else
      echo -e "${YELLOW}LUKS FIDO2 enrollment requires the module to be enabled.${NC}"
      echo -e "${YELLOW}You can enable it later from the Security menu.${NC}"
      return
    fi
  fi

  # Check how many keyslots already exist.
  # This requires root because cryptsetup luksDump needs to read the LUKS header
  # on the encrypted partition (normal users get lock/read errors).
  echo -e "${GREY}Reading LUKS metadata (sudo may prompt for password)...${NC}"
  local KEYSLOT_COUNT
  KEYSLOT_COUNT=$(_count_luks_keyslots)

  # Safety warnings adapted based on existing keyslots
  if [[ "$KEYSLOT_COUNT" -ge 1 ]]; then
    echo -e "${GREEN}✓ You have ${KEYSLOT_COUNT} keyslot(s) configured.${NC}"
    echo -e "At least one other method (likely a passphrase) can be used to decrypt the disk."
    echo -e "${YELLOW}If the YubiKey is lost, damaged, or not available, you will need${NC}"
    echo -e "${YELLOW}another valid keyslot (passphrase or another key) to boot.${NC}"
    echo ""
  else
    echo -e "${RED}════════════════════════════════════════════════════════════${NC}"
    echo -e "${RED}                    IMPORTANT SECURITY WARNING${NC}"
    echo -e "${RED}════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "${RED}Warning: No keyslots detected!${NC} This is unusual on a working CuriOS system."
    echo -e "${RED}Without any keyslots, you risk being locked out of your disk.${NC}"
    echo ""
    echo -e "${RED}════════════════════════════════════════════════════════════${NC}"
    echo ""
    if gum confirm "Create a recovery key now?" --default=true; then
      echo -e "${BLUE}Creating a LUKS recovery key...${NC}"
      echo -e "You will need to enter passphrase."
      echo ""
      sudo systemd-cryptenroll --recovery-key /dev/disk/by-label/curiosystem || true
      echo ""
      echo -e "${YELLOW}Store the printed recovery key in a safe place (password manager, printed paper, etc.).${NC}"
    fi
  fi

  echo -e "${BLUE}Ready to enroll the FIDO2 key for disk decryption.${NC}"
  echo ""
  echo -e "You will be prompted for:"
  echo -e "  1. An existing LUKS passphrase (to authorize the new keyslot)"
  echo -e "  2. Touching the YubiKey when it blinks"
  echo -e "  3. Setting a PIN for the key (if not already set)"
  echo ""

  if ! gum confirm "Proceed with FIDO2 enrollment now?"; then
    echo -e "${YELLOW}Enrollment cancelled.${NC}"
    return
  fi

  # Perform the actual enrollment
  if sudo systemd-cryptenroll \
    --fido2-device=auto \
    --fido2-with-client-pin=yes \
    /dev/disk/by-label/curiosystem; then

    echo ""
    echo -e "${GREEN}✓ YubiKey successfully enrolled for LUKS FIDO2!${NC}"
    echo ""
    echo -e "${YELLOW}Next steps:${NC}"
    echo -e "  1. Reboot and test that the YubiKey can unlock the disk"
    echo -e "  2. Keep your recovery passphrase in a safe place"
    echo -e "  3. Consider enrolling a second backup YubiKey"
    echo ""
  else
    echo ""
    echo -e "${RED}Enrollment failed.${NC}"
    echo -e "Common reasons:"
    echo -e "  • Wrong or mistyped LUKS passphrase"
    echo -e "  • YubiKey does not support hmac-secret extension"
    echo -e "  • Key already enrolled (you can add more keys)"
    echo ""
  fi

}

_get_tpm2_measured_boot_enabled() {
  curios-update --nixos-option curios.security.tpm2.measuredBoot 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "unknown"
}

# Enroll a TPM2 PIN + pcrlock policy for LUKS unlock (measured boot).
# Based on https://nix-community.github.io/lanzaboote/how-to-guides/enable-measured-boot.html
# The PIN is enforced IN ADDITION to the TPM (not a TPM-only auto-unlock):
#   systemd-cryptenroll --tpm2-device=auto --tpm2-with-pin=true \
#     --tpm2-pcrlock=/var/lib/systemd/pcrlock.json /dev/disk/by-label/curiosystem
_enroll_luks_tpm2_pin() {
  echo -e "${BLUE}LUKS TPM2 PIN Enrollment${NC}"
  echo ""

  local LUKS_ENABLED
  LUKS_ENABLED=$(_get_luks_enabled)

  if [[ "$LUKS_ENABLED" != "true" ]]; then
    echo -e "${YELLOW}This system does not appear to use CuriOS LUKS encryption.${NC}"
    echo -e "TPM2 PIN enrollment only makes sense on systems installed with full disk encryption."
    return
  fi

  if ! available systemd-cryptenroll; then
    echo -e "${RED}systemd-cryptenroll not found.${NC}"
    echo -e "This tool is required for TPM2 LUKS enrollment."
    return
  fi

  # Check for TPM2 device presence
  echo -e "${BLUE}Checking for TPM2 device...${NC}"
  local TPM2_LIST
  TPM2_LIST=$(systemd-cryptenroll --tpm2-device=list 2>/dev/null || true)

  if [[ -z "$TPM2_LIST" ]]; then
    echo -e "${YELLOW}No TPM2 device detected.${NC}"
    echo -e "Make sure your system has a TPM 2.0 chip enabled in the UEFI firmware."
    return
  fi

  echo -e "${GREEN}TPM2 device detected:${NC}"
  echo "$TPM2_LIST"
  echo ""

  # Check TPM2 module status — if disabled, redirect to the Secure Boot setup
  # function (which enables TPM2 properly: tpm2.enable + integrityCheck +
  # measuredBoot) instead of duplicating that logic here. The caller
  # (security_menu) returns to the menu after this function.
  local LANZA_ENABLED
  LANZA_ENABLED=$(_get_lanzaboote_enabled)
  local TPM2_ENABLED
  TPM2_ENABLED=$(_get_tpm2_enabled)

  if [[ "$LANZA_ENABLED" != "true" || "$TPM2_ENABLED" != "true" ]]; then
    echo -e "${YELLOW}The curios.security.tpm2.enable module is currently DISABLED.${NC}"
    echo -e "Use the ${BLUE}\"🔗 Enable Secure Boot with TPM2\"${NC} option first."
    echo ""
    if gum confirm "Go to \"🔗 Enable Secure Boot with TPM2\" now?"; then
      _enable_secure_boot
    else
      echo -e "${YELLOW}TPM2 PIN enrollment requires TPM2 to be enabled first. Returning to the Security menu.${NC}"
    fi
    echo ""
    return
  fi

  # Verify pcrlock.json exists (generated after first boot with measured boot)
  if [[ ! -f /var/lib/systemd/pcrlock.json ]]; then
    echo -e "${RED}════════════════════════════════════════════════════════════${NC}"
    echo -e "${RED}              PCRLOCK POLICY NOT FOUND${NC}"
    echo -e "${RED}════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "${YELLOW}/var/lib/systemd/pcrlock.json does not exist yet.${NC}"
    echo -e "This file is generated by systemd-pcrlock during the first boot with measured boot enabled."
    echo ""
    echo -e "Please ${BLUE}reboot your system once${NC}, then come back to this menu."
    echo ""
    return
  fi

  echo -e "${GREEN}✓ pcrlock policy found:${NC} /var/lib/systemd/pcrlock.json"
  echo ""

  # Check how many keyslots already exist (reuse existing helper)
  echo -e "${GREY}Reading LUKS metadata (sudo may prompt for password)...${NC}"
  local KEYSLOT_COUNT
  KEYSLOT_COUNT=$(_count_luks_keyslots)

  if [[ "$KEYSLOT_COUNT" -ge 1 ]]; then
    echo -e "${GREEN}✓ You have ${KEYSLOT_COUNT} keyslot(s) configured.${NC}"
    echo -e "At least one other method (likely a passphrase) can be used to decrypt the disk."
    echo ""
  else
    echo -e "${RED}════════════════════════════════════════════════════════════${NC}"
    echo -e "${RED}                    IMPORTANT SECURITY WARNING${NC}"
    echo -e "${RED}════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "${RED}Warning: No keyslots detected!${NC} This is unusual on a working CuriOS system."
    echo -e "${RED}Always keep a recovery passphrase — the TPM2 PIN slot alone is risky${NC}"
    echo -e "${RED}(TPM failure, firmware update, or moving the disk = lockout).${NC}"
    echo ""
    echo -e "${RED}════════════════════════════════════════════════════════════${NC}"
    echo ""
    if gum confirm "Create a recovery key now?" --default=true; then
      echo -e "${BLUE}Creating a LUKS recovery key...${NC}"
      echo -e "You will need to enter your passphrase."
      echo ""
      sudo systemd-cryptenroll --recovery-key /dev/disk/by-label/curiosystem || true
      echo ""
      echo -e "${YELLOW}Store the printed recovery key in a safe place (password manager, printed paper, etc.).${NC}"
      echo ""
    fi
  fi

  # Explain what the user will be prompted for
  echo -e "${BLUE}Ready to enroll the TPM2 PIN for disk decryption.${NC}"
  echo ""
  echo -e "${YELLOW}How it works:${NC}"
  echo -e "  • The LUKS slot is bound to the TPM2 + the pcrlock boot measurements (PCR 0,4,7)."
  echo -e "  • At boot, you will be asked for a ${BLUE}PIN${NC} (in addition to the TPM check)."
  echo -e "  • This is ${GREEN}not${NC} a TPM-only auto-unlock: the PIN is always required."
  echo ""
  echo -e "${YELLOW}⚠ Important caveats:${NC}"
  echo -e "  • This slot will NOT work if Secure Boot is disabled or its keys change (PCR 7)."
  echo -e "  • This slot will NOT work if the kernel/bootloader/initrd changes in ways not yet"
  echo -e "    covered by the pcrlock policy (run a system update after boot changes)."
  echo -e "  • This slot will NOT work if the disk is moved to another machine (different TPM)."
  echo -e "  • Always keep your passphrase/recovery key as a fallback."
  echo ""
  echo -e "You will be prompted for:"
  echo -e "  1. An existing LUKS passphrase (to authorize the new keyslot)"
  echo -e "  2. A new PIN for the TPM2 slot (entered twice)"
  echo ""

  if ! gum confirm "Proceed with TPM2 PIN enrollment now?"; then
    echo -e "${YELLOW}Enrollment cancelled.${NC}"
    return
  fi

  # Perform the actual enrollment (per lanzaboote measured boot guide)
  if sudo systemd-cryptenroll \
    --tpm2-device=auto \
    --tpm2-with-pin=true \
    --tpm2-pcrlock=/var/lib/systemd/pcrlock.json \
    /dev/disk/by-label/curiosystem; then

    echo ""
    echo -e "${GREEN}✓ TPM2 PIN successfully enrolled for LUKS measured boot!${NC}"
    echo ""
    echo -e "${YELLOW}Next steps:${NC}"
    echo -e "  1. Reboot and test that the TPM2 PIN can unlock the disk"
    echo -e "  2. Keep your recovery passphrase in a safe place (fallback if TPM/PCRs change)"
    echo -e "  3. After any kernel/bootloader update, run a system update so pcrlock is refreshed"
    echo ""
  else
    echo ""
    echo -e "${RED}Enrollment failed.${NC}"
    echo -e "Common reasons:"
    echo -e "  • Wrong or mistyped LUKS passphrase"
    echo -e "  • TPM 2.0 not properly enabled in UEFI firmware"
    echo -e "  • pcrlock.json missing or empty (reboot once with measured boot enabled first)"
    echo -e "  • TPM is in lockout mode (too many failed attempts)"
    echo ""
  fi
}

#------------- Secure Boot functions

_get_lanzaboote_enabled() {
  curios-update --nixos-option curios.bootefi.lanzaboote.enable 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "unknown"
}

_get_tpm2_enabled() {
  curios-update --nixos-option curios.security.tpm2.enable 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "unknown"
}

_get_secure_boot_status() {
  if ! available bootctl; then
    echo "unknown"
    return
  fi
  local status
  status=$(bootctl status 2>/dev/null | grep -i "^   Secure Boot:" | sed 's/.*Secure Boot: //' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)
  if [[ -z "$status" ]]; then
    echo "unknown"
    return
  fi
  echo "$status"
}

_cleanup_limine_bootloader() {
  # Limine was the bootloader before systemd-boot/Lanzaboote. Its UEFI boot
  # entry and its files on the ESP persist across system updates, so the
  # firmware may keep booting Limine even after switching bootloader.
  local limine_entries=""
  if available efibootmgr; then
    limine_entries=$(efibootmgr 2>/dev/null | grep -i "limine" | sed -n 's/^Boot\([0-9A-Fa-f]\{4\}\).*/\1/p' || true)
  fi
  local has_limine_files=false
  if [[ -d /boot/EFI/limine || -d /boot/limine ]]; then
    has_limine_files=true
  fi

  if [[ -z "$limine_entries" && "$has_limine_files" == "false" ]]; then
    return 0
  fi

  echo -e "${BLUE}Cleaning up Limine bootloader leftovers...${NC}"

  if [[ -n "$limine_entries" ]]; then
    while IFS= read -r entry; do
      if sudo efibootmgr --bootnum "$entry" --delete-bootnum 2>/dev/null; then
        echo -e "${GREEN}✓ Removed UEFI boot entry Boot${entry} (Limine)${NC}"
      else
        echo -e "${YELLOW}Could not remove UEFI boot entry Boot${entry}${NC}"
      fi
    done <<<"$limine_entries"
  fi

  if [[ "$has_limine_files" == "true" ]]; then
    sudo rm -rf /boot/EFI/limine /boot/limine
    echo -e "${GREEN}✓ Removed /boot/EFI/limine and /boot/limine from the ESP${NC}"
  fi

  # Make sure the active bootloader is installed on the ESP and registered in
  # the NVRAM. Skip when Lanzaboote is enabled: its activation installs the
  # signed systemd-boot stub itself, and `bootctl install` would overwrite it
  # with an unsigned binary (breaking Secure Boot).
  if [[ "$(_get_lanzaboote_enabled)" != "true" ]] && available bootctl; then
    if sudo bootctl install 2>/dev/null; then
      echo -e "${GREEN}✓ systemd-boot installed on the ESP (bootctl install)${NC}"
    fi
  fi

  # Change curios options
  sudo curios-update --update-module curios.bootefi.limine.enable null
  sudo curios-update --update-module curios.bootefi.limine.secureBoot.enable null
  sudo curios-update --update-module curios.bootefi.limine.secureBoot.firmware null
}

_enable_secure_boot() {
  echo -e "${BLUE}Secure Boot + TPM2 Setup${NC}"
  echo ""

  if ! available bootctl; then
    echo -e "${RED}bootctl command not found!${NC}"
    echo -e "This is required to check Secure Boot status."
    return
  fi

  if ! available efi-readvar; then
    echo -e "${RED}efi-readvar command not found!${NC}"
    echo -e "This is required to check Secure Boot certificates."
    return
  fi

  if ! available sbctl; then
    echo -e "${RED}sbctl command not found!${NC}"
    echo -e "This is required to check Secure Boot status."
    return
  fi

  # Step 1: Check current Secure Boot status
  local SB_STATUS
  SB_STATUS=$(_get_secure_boot_status)
  echo -e "${BLUE}Current Secure Boot status: ${YELLOW}${SB_STATUS}${NC}"
  echo ""

  if [[ "$SB_STATUS" == "enabled"* ]]; then
    echo -e "${GREEN}✓ Secure Boot is already enabled on this system!${NC}"
    echo ""
    return
  fi

  # Step 2: Check if we are in UEFI Setup Mode
  if [[ "$SB_STATUS" == *"setup"* ]]; then
    echo -e "${GREEN}✓ System is in UEFI Secure Boot Setup Mode.${NC}"
    # Step 2bis: Check if Lanzaboote is enabled
    local LANZA_ENABLED
    LANZA_ENABLED=$(_get_lanzaboote_enabled)
    local TPM2_ENABLED
    TPM2_ENABLED=$(_get_tpm2_enabled)

    if [[ "$LANZA_ENABLED" != "true" || "$TPM2_ENABLED" != "true" ]]; then
      echo -e "${YELLOW}Lanzaboote bootloader is currently NOT enabled on this system.${NC}"
      echo -e "Secure Boot with CuriOS requires the Lanzaboote bootloader."
      echo ""

      if gum confirm "Switch to Lanzaboote bootloader now?"; then
        echo -e "${BLUE}Enabling Lanzaboote bootloader...${NC}"
        sudo whoami 1>/dev/null
        gum spin --spinner dot --title "Enabling Lanzaboote bootloader..." --show-error -- sudo curios-update --update-module curios.bootefi.lanzaboote.enable true
        gum spin --spinner dot --title "Enabling TPM2..." --show-error -- sudo curios-update --update-module curios.security.tpm2.enable true
        gum spin --spinner dot --title "Enabling TPM2 integrity check..." --show-error -- sudo curios-update --update-module curios.security.tpm2.integrityCheck true
        gum spin --spinner dot --title "Enabling TPM2 measure boot..." --show-error -- sudo curios-update --update-module curios.security.tpm2.measuredBoot true
        echo ""
        echo -e "${BLUE}Applying system configuration. This can take several minutes...${NC}"
        sudo whoami 1>/dev/null
        gum spin --spinner dot --title "Updating system..." --show-error -- sudo curios-update --update
        echo -e "${GREEN}✓ Lanzaboote is now enabled!${NC}"
        echo ""
        # Re-check
        LANZA_ENABLED=$(_get_lanzaboote_enabled)
        TPM2_ENABLED=$(_get_tpm2_enabled)
        # Remove Limine bootloader leftovers (NVRAM entry + ESP files) if present,
        # then make sure the active bootloader is installed on the ESP.
        _cleanup_limine_bootloader
      else
        echo -e "${YELLOW}Secure Boot requires Lanzaboote. You can enable it later.${NC}"
        return
      fi
    fi

    if [[ "$LANZA_ENABLED" != "true" ]]; then
      echo -e "${RED}Failed to enable Lanzaboote. Please check the system configuration.${NC}"
      return
    fi

    if [[ "$TPM2_ENABLED" != "true" ]]; then
      echo -e "${RED}Failed to enable TPM2. Please check the system configuration.${NC}"
      return
    fi
    return
  fi

  # Step 3: If we are not in setup mode and not enabled, guide the user
  if [[ "$SB_STATUS" == "disabled"* ]]; then
    echo -e "${YELLOW}Your system is currently NOT in UEFI Secure Boot Setup Mode.${NC}"
    echo ""
    echo -e "To enable Secure Boot, you need to enter Setup Mode in your UEFI firmware."
    echo -e "This usually involves:"
    echo -e "  1. Rebooting the computer"
    echo -e "  2. In the boot menu, select ${BLUE}Reboot Into Firmware Interface${NC}"
    echo -e "  3. In the UEFI firmware, find the Secure Boot settings"
    echo -e "  4. Select ${BLUE}Reset to Setup Mode${NC} ${YELLOW}OR${NC} ${BLUE}Windows UEFI mode${NC} ${YELLOW}AND${NC} clear all keys"
    echo -e "  5. Save and exit, rebooting back to CuriOS"
    echo ""
    echo -e "${YELLOW}Important:${NC} Do not select 'Clear All Secure Boot Keys' on ThinkPad devices."
    echo -e "Use 'Reset to Setup Mode' instead."
    echo ""
    echo -e "Once back in CuriOS, open this menu again to complete the enrollment."
    echo ""

    if gum confirm "Reboot now to enter Firmware Setup?"; then
      systemctl reboot --firmware-setup
    else
      echo -e "${YELLOW}You can reboot later. Remember to run this menu again after entering Setup Mode.${NC}"
    fi
  fi
}

_disable_secure_boot() {
  echo -e "${RED}════════════════════════════════════════════════════════════${NC}"
  echo -e "${RED}              ⚠  DISABLE SECURE BOOT WARNING  ⚠${NC}"
  echo -e "${RED}════════════════════════════════════════════════════════════${NC}"
  echo ""
  echo -e "${YELLOW}This will DISABLE the following on your system:${NC}"
  echo -e "  • Secure Boot"
  echo -e "  • TPM2 module"
  echo -e "  • TPM2 integrity check"
  echo -e "  • TPM2 measured boot"
  echo ""
  echo -e "${RED}Consequences:${NC}"
  echo -e "  • Your system will boot ${RED}WITHOUT${NC} Secure Boot protection."
  echo -e "  • TPM2-based disk decryption (PIN/measured boot) will stop working."
  echo -e "  • The system becomes vulnerable to boot-level attacks (evil maid, etc.)."
  echo ""
  echo -e "${YELLOW}You will be prompted for your sudo password if needed.${NC}"
  echo ""

  if ! gum confirm "Are you ABSOLUTELY SURE you want to disable Secure Boot with TPM2?" --default=false; then
    echo -e "${GREEN}Operation cancelled.${NC}"
    return
  fi

  # Double confirmation for such a destructive action
  if ! gum confirm "Final confirmation: disable Secure Boot + TPM2 now?" --default=false; then
    echo -e "${GREEN}Operation cancelled.${NC}"
    return
  fi

  echo ""
  echo -e "${BLUE}Disabling Secure Boot + TPM2 modules...${NC}"
  sudo whoami 1>/dev/null # Force prompt for sudo password now
  gum spin --spinner dot --title "Disabling Lanzaboote bootloader..." --show-error -- sudo curios-update --update-module curios.bootefi.lanzaboote.enable false
  gum spin --spinner dot --title "Disabling TPM2..." --show-error -- sudo curios-update --update-module curios.security.tpm2.enable false
  gum spin --spinner dot --title "Disabling TPM2 integrity check..." --show-error -- sudo curios-update --update-module curios.security.tpm2.integrityCheck false
  gum spin --spinner dot --title "Disabling TPM2 measured boot..." --show-error -- sudo curios-update --update-module curios.security.tpm2.measuredBoot false
  echo ""

  # Clean up Limine bootloader leftovers and ensure the active bootloader is installed
  _cleanup_limine_bootloader

  echo ""
  echo -e "${BLUE}Applying system configuration. This can take several minutes...${NC}"
  echo -e "${YELLOW}You will be prompted for your sudo password if needed.${NC}"
  sudo whoami 1>/dev/null # Force prompt for sudo password now
  gum spin --spinner dot --title "Updating system..." --show-error -- sudo curios-update --update

  echo ""
  echo -e "${GREEN}✓ Secure Boot with TPM2 has been disabled.${NC}"
  echo -e "${YELLOW}A reboot is required for the changes to take full effect.${NC}"
  echo ""

  if gum confirm "Reboot now?"; then
    systemctl reboot
  else
    echo -e "${YELLOW}You can reboot later."
  fi
}

#------------- AppArmor functions

_get_anssi_reinforced_enabled() {
  curios-update --nixos-option curios.hardened.anssi.reinforced.enable 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "unknown"
}

_get_anssi_rule45_enabled() {
  curios-update --nixos-option curios.hardened.anssi.reinforced.rule45 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "unknown"
}

_get_hardened_apparmor_profiles_enabled() {
  curios-update --nixos-option curios.hardened.apparmor-profiles.enable 2>/dev/null |
    sed -n '/^Value:/{n;p;}' | tr -d ' " ' || echo "unknown"
}

_enable_apparmor() {
  echo -e "${BLUE}AppArmor security module (Mandatory Access Control)${NC}"

  local ANSSI_REINFORCED_ENABLED
  ANSSI_REINFORCED_ENABLED=$(_get_anssi_reinforced_enabled)
  local ANSSI_RULE45_ENABLED
  ANSSI_RULE45_ENABLED=$(_get_anssi_rule45_enabled)
  local APPARMOR_PROFILES_ENABLED
  APPARMOR_PROFILES_ENABLED=$(_get_hardened_apparmor_profiles_enabled)

  if ! available aa-status || [[ "$ANSSI_REINFORCED_ENABLED" != "true" ]] || [[ "$ANSSI_RULE45_ENABLED" != "true" ]] || [[ "$APPARMOR_PROFILES_ENABLED" != "true" ]]; then
    echo -e "${YELLOW}AppArmor is currently DISABLED or incomplete on this system.${NC}"
    echo -e "Mandatory Access Control will not be applied until enabled."
    echo ""

    if gum confirm "Enable AppArmor now?"; then
      echo -e "${YELLOW}You will be prompted for your sudo password if needed.${NC}"
      sudo whoami 1>/dev/null # Force prompt for sudo password now
      gum spin --spinner dot --title "Enabling hardened reinforced rules..." --show-error -- sudo curios-update --update-module curios.hardened.anssi.reinforced.enable true
      gum spin --spinner dot --title "Enabling hardened AppArmor rule..." --show-error -- sudo curios-update --update-module curios.hardened.anssi.reinforced.rule45 true
      gum spin --spinner dot --title "Enabling CuriOS AppArmor profiles..." --show-error -- sudo curios-update --update-module curios.hardened.apparmor-profiles.enable true
      echo ""
      echo -e "${BLUE}Applying system configuration. This can take several minutes...${NC}"
      echo -e "${YELLOW}You will be prompted for your sudo password if needed.${NC}"
      sudo whoami 1>/dev/null # Force prompt for sudo password now
      gum spin --spinner dot --title "Updating system..." --show-error -- sudo curios-update --update
    else
      return
    fi
  fi

  if aa-status --enabled; then
    echo -e "${GREEN}✓ AppArmor is enabled!${NC}"
    local ENFORCE_COUNT
    ENFORCE_COUNT=$(sudo aa-status --count --show=profiles --filter.mode=enforce 2>/dev/null | tail -n1 | tr -d '[:space:]')
    ENFORCE_COUNT=${ENFORCE_COUNT:-0}
    if [[ "$ENFORCE_COUNT" -eq 0 ]]; then
      echo -e "${YELLOW}⚠ No profiles in enforce mode. No AppArmor rules will actually be applied.${NC}"
    else
      echo -e "${GREEN}✓ ${ENFORCE_COUNT} profiles in enforce mode${NC}"
    fi
    local COMPLAIN_COUNT
    COMPLAIN_COUNT=$(sudo aa-status --count --show=profiles --filter.mode=complain 2>/dev/null | tail -n1 | tr -d '[:space:]')
    COMPLAIN_COUNT=${COMPLAIN_COUNT:-0}
    if [[ "$COMPLAIN_COUNT" -gt 0 ]]; then
      echo -e "${YELLOW}⚠ ${COMPLAIN_COUNT} profiles in complain mode. Actions will only be logged NOT enforced!${NC}"
    fi
    echo ""
    sudo aa-status --show=profiles
    echo ""
  else
    echo -e "${RED}AppArmor installation went wrong!${NC}"
    echo -e "Check documentation on: https://github.com/CuriosLabs/CuriOS/blob/master/docs/security.md"
    echo ""
  fi
}
