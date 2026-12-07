"""Validate effective stock OpenSSH settings independently of keyword casing."""


def validate_effective(output, user):
    settings = {}
    for line in output.splitlines():
        key, separator, value = line.partition(' ')
        if separator:
            settings.setdefault(key.casefold(), []).append(value.strip())
    expected = dict(listenaddress='127.0.0.1:22', addressfamily='inet',
                    passwordauthentication='no', kbdinteractiveauthentication='no',
                    permitrootlogin='no', usepam='yes', authenticationmethods='publickey',
                    pubkeyauthentication='yes', allowusers=user, allowtcpforwarding='local',
                    permitopen='127.0.0.1:8000', gatewayports='no', allowstreamlocalforwarding='no',
                    allowagentforwarding='no', x11forwarding='no', permittunnel='no',
                    permituserrc='no', permituserenvironment='no', permittty='yes')
    for key, value in expected.items():
        if settings.get(key) != [value]:
            raise RuntimeError('missing or unsafe effective SSH setting: ' + key)
    return settings
