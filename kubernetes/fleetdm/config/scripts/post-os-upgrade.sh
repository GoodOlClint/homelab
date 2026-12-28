#!/bin/bash
# Fleet runs this when the policy "follow-up has run for this macOS build" fails. Every step is safe to repeat.
set -euo pipefail
cd /

# A macOS update restores Apple's copy of both; the two commands are mSCP's fixes for
# os_install_log_retention_configure and os_unlock_active_user_session_disable.
/usr/bin/sed -i '' "s|^\* file /var/log/install.log.*|* file /var/log/install.log format='\$((Time)(JZ)) \$Host \$(Sender)[\$(PID)]: \$Message' rotate=utc compress file_max=50M size_only ttl=365|" /etc/asl/com.apple.install
if ! grep -q '^\* file /var/log/install.log .*ttl=365' /etc/asl/com.apple.install || grep -q 'all_max' /etc/asl/com.apple.install; then
  echo "/etc/asl/com.apple.install did not take the retention setting" >&2
  exit 1
fi
/usr/bin/security -q authorizationdb write system.login.screensaver authenticate-session-owner

# omlx builds --with-custom-kernel, which needs the Metal compiler; a new Xcode needs its own copy downloaded.
if [ -d /Applications/Xcode.app ] && [ -d /opt/homebrew ]; then
  owner=$(stat -f %Su /opt/homebrew)
  metal() { sudo -u "$owner" -H /usr/bin/xcrun metal --version >/dev/null 2>&1; }
  if ! metal; then
    /usr/bin/xcodebuild -runFirstLaunch
    sudo -u "$owner" -H /bin/sh -c 'rm -f "$(getconf DARWIN_USER_TEMP_DIR)xcrun_db" /tmp/xcrun_db'
    metal || sudo -u "$owner" -H /usr/bin/xcodebuild -downloadComponent MetalToolchain
    metal || { echo "the Metal compiler still fails after the download" >&2; exit 1; }
  fi
  echo "Metal compiler answers"
fi

# An old mtime fails the freshness policy, so Fleet reruns cis-compliance-check.sh; the recorded findings stay.
audit=/Library/Preferences/org.cis_lvl1_studio.audit.plist
if [ -e "$audit" ]; then touch -t 200001010000 "$audit"; fi

build=$(/usr/bin/sw_vers -buildVersion)
/usr/bin/defaults write /Library/Preferences/local.post-os-upgrade build -string "$build"
echo "follow-up done for build $build"
