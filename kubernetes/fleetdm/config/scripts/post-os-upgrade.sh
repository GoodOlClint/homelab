#!/bin/bash
# Fleet runs this when the policy "follow-up has run for this macOS build" fails. Every step is safe to repeat.
set -euo pipefail
cd /

# A macOS update restores Apple's copy of both; the two commands are mSCP's fixes for
# os_install_log_retention_configure and os_unlock_active_user_session_disable.
/usr/bin/sed -i '' "s|^\* file /var/log/install.log.*|* file /var/log/install.log format='\$((Time)(JZ)) \$Host \$(Sender)[\$(PID)]: \$Message' rotate=utc compress file_max=50M size_only ttl=365|" /etc/asl/com.apple.install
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

# With no results file the freshness policy fails, and Fleet reruns cis-compliance-check.sh.
rm -f /Library/Preferences/org.cis_lvl1_studio.audit.plist

build=$(/usr/bin/sw_vers -buildVersion)
/usr/bin/defaults write /Library/Preferences/local.post-os-upgrade build -string "$build"
echo "follow-up done for build $build"
