# PAM: was this account's finger recognised at the login screen just now? The
# pass is taken before it is checked, so it never works twice.
case $PAM_USER in "" | */*) exit 1 ;; esac
taken=$(mktemp /run/fingerprint-login/pass/taken.XXXXXX)
trap 'rm -f "$taken"' EXIT
mv "/run/fingerprint-login/pass/user-$PAM_USER" "$taken"
now=$(cut -d. -f1 /proc/uptime)
[ $((now - $(cat "$taken"))) -le 10 ]
