"""Earth Rally Leaderboards: the companion beside the game (docs/research-online-leaderboards.md, section 1).

BeamNG's Lua cannot reach the internet (its sockets only reach this computer and the LAN, and it has no HTTPS), so the
mod talks to this program on 127.0.0.1 and this program talks to the board's server over HTTPS. One file, Python's
standard library only, so BeamNG.Earth's add-ons page can run it with its own Python (add-on kind "companion").

    python earth_rally_online.py [--port 47820] [--server URL] [--stats-server URL] [--data DIR]

The mod's side is earthRally/online.lua. Each line it sends is one JSON request, {"id": n, "op": ..., ...}, and each
line back is the answer, {"id": n, "ok": true | false, ...}, in whatever order they finish. Ops:

    hello                               -> {version, server, stats, player: {name} | null, queued}
    register {name}                     -> {player: {name}}         (a new player, or a new name for this one)
    start {stage}                       -> {token, stageId}
    submit {run}                        -> the server's answer; {queued: true} when the server cannot be reached
    board {stage, board, top, n}        -> the server's answer
    report {runId, why}                 -> {}
    stats {events}                      -> {} once the stats server took them; {status} when it refused them

Stats (#76) are the player's separate opt-in, decided in the game (earthRally/stats.lua, which keeps the queue and a
word-for-word copy of what it sent). They go to their own server (--stats-server), with no player id or secret:
the leaderboard's identity never travels with them.

The player's id and secret are kept in DATA/player.json, and runs that could not be sent in DATA/queue.json (sent again
every RETRY_S while this runs). DATA is ~/.earth_rally_online by default: not beside this file, which BeamNG.Earth
replaces when the add-on is updated. A player the server no longer knows (its database was reset) is forgotten, so
the next name picked makes a new one.
"""
import argparse
import json
import logging
import os
import socketserver
import ssl
import sys
import threading
import time
import urllib.error
import urllib.request

VERSION = "0.2.1"
DEFAULT_PORT = 47820
# The board's address once it is deployed (online/worker); --server or EARTH_RALLY_BOARD overrides it.
DEFAULT_SERVER = os.environ.get("EARTH_RALLY_BOARD", "https://earth-rally-board.station68.workers.dev")
# The stats server (server/ in the repo); --stats-server or EARTH_RALLY_STATS overrides it, "" turns stats off here.
DEFAULT_STATS = os.environ.get("EARTH_RALLY_STATS", "https://earth-rally-stats.station68.workers.dev")
STATS_MAX = 50
HTTP_TIMEOUT_S = 15
RETRY_S = 60
LINE_MAX = 4 << 20
QUEUE_MAX = 200

log = logging.getLogger("earth_rally_online")

# Roots the board's certificates come from (#81): ISRG Root X1, X2 and YE (Let's Encrypt, which workers.dev uses now) and
# GTS Root R1-R4 (Google Trust Services, Cloudflare's other CA). Used only when the PC's own certificate stores fail the
# check, e.g. an expired certificate with the same name as a root in Windows, which Python trusts and browsers replace.
# From letsencrypt.org/certificates and pki.goog/repository; SHA-256 checked against Windows' copy of ISRG Root X1.
OWN_ROOTS = """-----BEGIN CERTIFICATE-----
MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAw
TzELMAkGA1UEBhMCVVMxKTAnBgNVBAoTIEludGVybmV0IFNlY3VyaXR5IFJlc2Vh
cmNoIEdyb3VwMRUwEwYDVQQDEwxJU1JHIFJvb3QgWDEwHhcNMTUwNjA0MTEwNDM4
WhcNMzUwNjA0MTEwNDM4WjBPMQswCQYDVQQGEwJVUzEpMCcGA1UEChMgSW50ZXJu
ZXQgU2VjdXJpdHkgUmVzZWFyY2ggR3JvdXAxFTATBgNVBAMTDElTUkcgUm9vdCBY
MTCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBAK3oJHP0FDfzm54rVygc
h77ct984kIxuPOZXoHj3dcKi/vVqbvYATyjb3miGbESTtrFj/RQSa78f0uoxmyF+
0TM8ukj13Xnfs7j/EvEhmkvBioZxaUpmZmyPfjxwv60pIgbz5MDmgK7iS4+3mX6U
A5/TR5d8mUgjU+g4rk8Kb4Mu0UlXjIB0ttov0DiNewNwIRt18jA8+o+u3dpjq+sW
T8KOEUt+zwvo/7V3LvSye0rgTBIlDHCNAymg4VMk7BPZ7hm/ELNKjD+Jo2FR3qyH
B5T0Y3HsLuJvW5iB4YlcNHlsdu87kGJ55tukmi8mxdAQ4Q7e2RCOFvu396j3x+UC
B5iPNgiV5+I3lg02dZ77DnKxHZu8A/lJBdiB3QW0KtZB6awBdpUKD9jf1b0SHzUv
KBds0pjBqAlkd25HN7rOrFleaJ1/ctaJxQZBKT5ZPt0m9STJEadao0xAH0ahmbWn
OlFuhjuefXKnEgV4We0+UXgVCwOPjdAvBbI+e0ocS3MFEvzG6uBQE3xDk3SzynTn
jh8BCNAw1FtxNrQHusEwMFxIt4I7mKZ9YIqioymCzLq9gwQbooMDQaHWBfEbwrbw
qHyGO0aoSCqI3Haadr8faqU9GY/rOPNk3sgrDQoo//fb4hVC1CLQJ13hef4Y53CI
rU7m2Ys6xt0nUW7/vGT1M0NPAgMBAAGjQjBAMA4GA1UdDwEB/wQEAwIBBjAPBgNV
HRMBAf8EBTADAQH/MB0GA1UdDgQWBBR5tFnme7bl5AFzgAiIyBpY9umbbjANBgkq
hkiG9w0BAQsFAAOCAgEAVR9YqbyyqFDQDLHYGmkgJykIrGF1XIpu+ILlaS/V9lZL
ubhzEFnTIZd+50xx+7LSYK05qAvqFyFWhfFQDlnrzuBZ6brJFe+GnY+EgPbk6ZGQ
3BebYhtF8GaV0nxvwuo77x/Py9auJ/GpsMiu/X1+mvoiBOv/2X/qkSsisRcOj/KK
NFtY2PwByVS5uCbMiogziUwthDyC3+6WVwW6LLv3xLfHTjuCvjHIInNzktHCgKQ5
ORAzI4JMPJ+GslWYHb4phowim57iaztXOoJwTdwJx4nLCgdNbOhdjsnvzqvHu7Ur
TkXWStAmzOVyyghqpZXjFaH3pO3JLF+l+/+sKAIuvtd7u+Nxe5AW0wdeRlN8NwdC
jNPElpzVmbUq4JUagEiuTDkHzsxHpFKVK7q4+63SM1N95R1NbdWhscdCb+ZAJzVc
oyi3B43njTOQ5yOf+1CceWxG1bQVs5ZufpsMljq4Ui0/1lvh+wjChP4kqKOJ2qxq
4RgqsahDYVvTH9w7jXbyLeiNdd8XM2w9U/t7y0Ff/9yi0GE44Za4rF2LN9d11TPA
mRGunUHBcnWEvgJBQl9nJEiU0Zsnvgc/ubhPgXRR4Xq37Z0j4r7g1SgEEzwxA57d
emyPxgcYxn/eR44/KJ4EBs+lVDR3veyJm+kXQ99b21/+jh5Xos1AnX5iItreGCc=
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
MIICGzCCAaGgAwIBAgIQQdKd0XLq7qeAwSxs6S+HUjAKBggqhkjOPQQDAzBPMQsw
CQYDVQQGEwJVUzEpMCcGA1UEChMgSW50ZXJuZXQgU2VjdXJpdHkgUmVzZWFyY2gg
R3JvdXAxFTATBgNVBAMTDElTUkcgUm9vdCBYMjAeFw0yMDA5MDQwMDAwMDBaFw00
MDA5MTcxNjAwMDBaME8xCzAJBgNVBAYTAlVTMSkwJwYDVQQKEyBJbnRlcm5ldCBT
ZWN1cml0eSBSZXNlYXJjaCBHcm91cDEVMBMGA1UEAxMMSVNSRyBSb290IFgyMHYw
EAYHKoZIzj0CAQYFK4EEACIDYgAEzZvVn4CDCuwJSvMWSj5cz3es3mcFDR0HttwW
+1qLFNvicWDEukWVEYmO6gbf9yoWHKS5xcUy4APgHoIYOIvXRdgKam7mAHf7AlF9
ItgKbppbd9/w+kHsOdx1ymgHDB/qo0IwQDAOBgNVHQ8BAf8EBAMCAQYwDwYDVR0T
AQH/BAUwAwEB/zAdBgNVHQ4EFgQUfEKWrt5LSDv6kviejM9ti6lyN5UwCgYIKoZI
zj0EAwMDaAAwZQIwe3lORlCEwkSHRhtFcP9Ymd70/aTSVaYgLXTWNLxBo1BfASdW
tL4ndQavEi51mI38AjEAi/V3bNTIZargCyzuFJ0nN6T5U6VR5CmD1/iQMVtCnwr1
/q4AaOeMSQ+2b1tbFfLn
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
MIIB2TCCAWCgAwIBAgIRAKQCa6LvbHwg1AR+XmWmk4AwCgYIKoZIzj0EAwMwLjEL
MAkGA1UEBhMCVVMxDTALBgNVBAoTBElTUkcxEDAOBgNVBAMTB1Jvb3QgWUUwHhcN
MjUwOTAzMDAwMDAwWhcNNDUwOTAyMjM1OTU5WjAuMQswCQYDVQQGEwJVUzENMAsG
A1UEChMESVNSRzEQMA4GA1UEAxMHUm9vdCBZRTB2MBAGByqGSM49AgEGBSuBBAAi
A2IABDwS/6vhrcVqcbBo+wgdI3fwn9x7DNJJOY/lTOti0vkwuRN87RhEhTH17E7X
yFjWsPYhIPt/wzOqxTd2b+4ZJNy9ID04YywF9U5zasDVyGSNErVNtz8uSGh5izW8
7j77GaNCMEAwDgYDVR0PAQH/BAQDAgEGMA8GA1UdEwEB/wQFMAMBAf8wHQYDVR0O
BBYEFKPIJlqOoUzQNWP8myPIOq5W809WMAoGCCqGSM49BAMDA2cAMGQCMHhMr8N9
LdL1VQKs9BdV81r76eXRB6mtjuNjzk6/lBsPNToWLTDzGYgtQKO1jl63uAIwGV7m
onyF377c+MM1oqVNs17sgu7F9YKZwgLmVbeOMDbKAXHtKMDLbiGllCcs8f47
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
MIIFVzCCAz+gAwIBAgINAgPlk28xsBNJiGuiFzANBgkqhkiG9w0BAQwFADBHMQsw
CQYDVQQGEwJVUzEiMCAGA1UEChMZR29vZ2xlIFRydXN0IFNlcnZpY2VzIExMQzEU
MBIGA1UEAxMLR1RTIFJvb3QgUjEwHhcNMTYwNjIyMDAwMDAwWhcNMzYwNjIyMDAw
MDAwWjBHMQswCQYDVQQGEwJVUzEiMCAGA1UEChMZR29vZ2xlIFRydXN0IFNlcnZp
Y2VzIExMQzEUMBIGA1UEAxMLR1RTIFJvb3QgUjEwggIiMA0GCSqGSIb3DQEBAQUA
A4ICDwAwggIKAoICAQC2EQKLHuOhd5s73L+UPreVp0A8of2C+X0yBoJx9vaMf/vo
27xqLpeXo4xL+Sv2sfnOhB2x+cWX3u+58qPpvBKJXqeqUqv4IyfLpLGcY9vXmX7w
Cl7raKb0xlpHDU0QM+NOsROjyBhsS+z8CZDfnWQpJSMHobTSPS5g4M/SCYe7zUjw
TcLCeoiKu7rPWRnWr4+wB7CeMfGCwcDfLqZtbBkOtdh+JhpFAz2weaSUKK0Pfybl
qAj+lug8aJRT7oM6iCsVlgmy4HqMLnXWnOunVmSPlk9orj2XwoSPwLxAwAtcvfaH
szVsrBhQf4TgTM2S0yDpM7xSma8ytSmzJSq0SPly4cpk9+aCEI3oncKKiPo4Zor8
Y/kB+Xj9e1x3+naH+uzfsQ55lVe0vSbv1gHR6xYKu44LtcXFilWr06zqkUspzBmk
MiVOKvFlRNACzqrOSbTqn3yDsEB750Orp2yjj32JgfpMpf/VjsPOS+C12LOORc92
wO1AK/1TD7Cn1TsNsYqiA94xrcx36m97PtbfkSIS5r762DL8EGMUUXLeXdYWk70p
aDPvOmbsB4om3xPXV2V4J95eSRQAogB/mqghtqmxlbCluQ0WEdrHbEg8QOB+DVrN
VjzRlwW5y0vtOUucxD/SVRNuJLDWcfr0wbrM7Rv1/oFB2ACYPTrIrnqYNxgFlQID
AQABo0IwQDAOBgNVHQ8BAf8EBAMCAYYwDwYDVR0TAQH/BAUwAwEB/zAdBgNVHQ4E
FgQU5K8rJnEaK0gnhS9SZizv8IkTcT4wDQYJKoZIhvcNAQEMBQADggIBAJ+qQibb
C5u+/x6Wki4+omVKapi6Ist9wTrYggoGxval3sBOh2Z5ofmmWJyq+bXmYOfg6LEe
QkEzCzc9zolwFcq1JKjPa7XSQCGYzyI0zzvFIoTgxQ6KfF2I5DUkzps+GlQebtuy
h6f88/qBVRRiClmpIgUxPoLW7ttXNLwzldMXG+gnoot7TiYaelpkttGsN/H9oPM4
7HLwEXWdyzRSjeZ2axfG34arJ45JK3VmgRAhpuo+9K4l/3wV3s6MJT/KYnAK9y8J
ZgfIPxz88NtFMN9iiMG1D53Dn0reWVlHxYciNuaCp+0KueIHoI17eko8cdLiA6Ef
MgfdG+RCzgwARWGAtQsgWSl4vflVy2PFPEz0tv/bal8xa5meLMFrUKTX5hgUvYU/
Z6tGn6D/Qqc6f1zLXbBwHSs09dR2CQzreExZBfMzQsNhFRAbd03OIozUhfJFfbdT
6u9AWpQKXCBfTkBdYiJ23//OYb2MI3jSNwLgjt7RETeJ9r/tSQdirpLsQBqvFAnZ
0E6yove+7u7Y/9waLd64NnHi/Hm3lCXRSHNboTXns5lndcEZOitHTtNCjv0xyBZm
2tIMPNuzjsmhDYAPexZ3FL//2wmUspO8IFgV6dtxQ/PeEMMA3KgqlbbC1j+Qa3bb
bP6MvPJwNQzcmRk13NfIRmPVNnGuV/u3gm3c
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
MIIFVzCCAz+gAwIBAgINAgPlrsWNBCUaqxElqjANBgkqhkiG9w0BAQwFADBHMQsw
CQYDVQQGEwJVUzEiMCAGA1UEChMZR29vZ2xlIFRydXN0IFNlcnZpY2VzIExMQzEU
MBIGA1UEAxMLR1RTIFJvb3QgUjIwHhcNMTYwNjIyMDAwMDAwWhcNMzYwNjIyMDAw
MDAwWjBHMQswCQYDVQQGEwJVUzEiMCAGA1UEChMZR29vZ2xlIFRydXN0IFNlcnZp
Y2VzIExMQzEUMBIGA1UEAxMLR1RTIFJvb3QgUjIwggIiMA0GCSqGSIb3DQEBAQUA
A4ICDwAwggIKAoICAQDO3v2m++zsFDQ8BwZabFn3GTXd98GdVarTzTukk3LvCvpt
nfbwhYBboUhSnznFt+4orO/LdmgUud+tAWyZH8QiHZ/+cnfgLFuv5AS/T3KgGjSY
6Dlo7JUle3ah5mm5hRm9iYz+re026nO8/4Piy33B0s5Ks40FnotJk9/BW9BuXvAu
MC6C/Pq8tBcKSOWIm8Wba96wyrQD8Nr0kLhlZPdcTK3ofmZemde4wj7I0BOdre7k
RXuJVfeKH2JShBKzwkCX44ofR5GmdFrS+LFjKBC4swm4VndAoiaYecb+3yXuPuWg
f9RhD1FLPD+M2uFwdNjCaKH5wQzpoeJ/u1U8dgbuak7MkogwTZq9TwtImoS1mKPV
+3PBV2HdKFZ1E66HjucMUQkQdYhMvI35ezzUIkgfKtzra7tEscszcTJGr61K8Yzo
dDqs5xoic4DSMPclQsciOzsSrZYuxsN2B6ogtzVJV+mSSeh2FnIxZyuWfoqjx5RW
Ir9qS34BIbIjMt/kmkRtWVtd9QCgHJvGeJeNkP+byKq0rxFROV7Z+2et1VsRnTKa
G73VululycslaVNVJ1zgyjbLiGH7HrfQy+4W+9OmTN6SpdTi3/UGVN4unUu0kzCq
gc7dGtxRcw1PcOnlthYhGXmy5okLdWTK1au8CcEYof/UVKGFPP0UJAOyh9OktwID
AQABo0IwQDAOBgNVHQ8BAf8EBAMCAYYwDwYDVR0TAQH/BAUwAwEB/zAdBgNVHQ4E
FgQUu//KjiOfT5nK2+JopqUVJxce2Q4wDQYJKoZIhvcNAQEMBQADggIBAB/Kzt3H
vqGf2SdMC9wXmBFqiN495nFWcrKeGk6c1SuYJF2ba3uwM4IJvd8lRuqYnrYb/oM8
0mJhwQTtzuDFycgTE1XnqGOtjHsB/ncw4c5omwX4Eu55MaBBRTUoCnGkJE+M3DyC
B19m3H0Q/gxhswWV7uGugQ+o+MePTagjAiZrHYNSVc61LwDKgEDg4XSsYPWHgJ2u
NmSRXbBoGOqKYcl3qJfEycel/FVL8/B/uWU9J2jQzGv6U53hkRrJXRqWbTKH7QMg
yALOWr7Z6v2yTcQvG99fevX4i8buMTolUVVnjWQye+mew4K6Ki3pHrTgSAai/Gev
HyICc/sgCq+dVEuhzf9gR7A/Xe8bVr2XIZYtCtFenTgCR2y59PYjJbigapordwj6
xLEokCZYCDzifqrXPW+6MYgKBesntaFJ7qBFVHvmJ2WZICGoo7z7GJa7Um8M7YNR
TOlZ4iBgxcJlkoKM8xAfDoqXvneCbT+PHV28SSe9zE8P4c52hgQjxcCMElv924Sg
JPFI/2R80L5cFtHvma3AH/vLrrw4IgYmZNralw4/KBVEqE8AyvCazM90arQ+POuV
7LXTWtiBmelDGDfrs7vRWGJB82bSj6p4lVQgw1oudCvV0b4YacCs1aTPObpRhANl
6WLAYv7YTVWW4tAR+kg0Eeye7QUd5MjWHYbL
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
MIICCTCCAY6gAwIBAgINAgPluILrIPglJ209ZjAKBggqhkjOPQQDAzBHMQswCQYD
VQQGEwJVUzEiMCAGA1UEChMZR29vZ2xlIFRydXN0IFNlcnZpY2VzIExMQzEUMBIG
A1UEAxMLR1RTIFJvb3QgUjMwHhcNMTYwNjIyMDAwMDAwWhcNMzYwNjIyMDAwMDAw
WjBHMQswCQYDVQQGEwJVUzEiMCAGA1UEChMZR29vZ2xlIFRydXN0IFNlcnZpY2Vz
IExMQzEUMBIGA1UEAxMLR1RTIFJvb3QgUjMwdjAQBgcqhkjOPQIBBgUrgQQAIgNi
AAQfTzOHMymKoYTey8chWEGJ6ladK0uFxh1MJ7x/JlFyb+Kf1qPKzEUURout736G
jOyxfi//qXGdGIRFBEFVbivqJn+7kAHjSxm65FSWRQmx1WyRRK2EE46ajA2ADDL2
4CejQjBAMA4GA1UdDwEB/wQEAwIBhjAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQW
BBTB8Sa6oC2uhYHP0/EqEr24Cmf9vDAKBggqhkjOPQQDAwNpADBmAjEA9uEglRR7
VKOQFhG/hMjqb2sXnh5GmCCbn9MN2azTL818+FsuVbu/3ZL3pAzcMeGiAjEA/Jdm
ZuVDFhOD3cffL74UOO0BzrEXGhF16b0DjyZ+hOXJYKaV11RZt+cRLInUue4X
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
MIICCTCCAY6gAwIBAgINAgPlwGjvYxqccpBQUjAKBggqhkjOPQQDAzBHMQswCQYD
VQQGEwJVUzEiMCAGA1UEChMZR29vZ2xlIFRydXN0IFNlcnZpY2VzIExMQzEUMBIG
A1UEAxMLR1RTIFJvb3QgUjQwHhcNMTYwNjIyMDAwMDAwWhcNMzYwNjIyMDAwMDAw
WjBHMQswCQYDVQQGEwJVUzEiMCAGA1UEChMZR29vZ2xlIFRydXN0IFNlcnZpY2Vz
IExMQzEUMBIGA1UEAxMLR1RTIFJvb3QgUjQwdjAQBgcqhkjOPQIBBgUrgQQAIgNi
AATzdHOnaItgrkO4NcWBMHtLSZ37wWHO5t5GvWvVYRg1rkDdc/eJkTBa6zzuhXyi
QHY7qca4R9gq55KRanPpsXI5nymfopjTX15YhmUPoYRlBtHci8nHc8iMai/lxKvR
HYqjQjBAMA4GA1UdDwEB/wQEAwIBhjAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQW
BBSATNbrdP9JNqPV2Py1PsVq8JQdjDAKBggqhkjOPQQDAwNpADBmAjEA6ED/g94D
9J+uHXqnLrmvT/aDHQ4thQEd0dlq7A/Cr8deVl5c1RxYIigL9zC2L7F8AjEA8GE8
p/SgguMh1YQdc4acLa/KNJvxn7kjNuK8YAOdgLOaVsjh4rsUecrNIdSUtUlD
-----END CERTIFICATE-----
"""
# OpenSSL's verify codes for a certificate out of its dates: with our own roots too, the PC's clock is the likely cause.
CERT_DATE_CODES = (9, 10)  # X509_V_ERR_CERT_NOT_YET_VALID, X509_V_ERR_CERT_HAS_EXPIRED


class Board:
    """The server, the player's identity and the queue of runs not sent yet."""

    def __init__(self, server, data_dir, opener=None, legacy_dir=None, stats_server=""):
        self.server = server.rstrip("/")
        self.stats_server = (stats_server or "").rstrip("/")
        self.data = data_dir
        self.lock = threading.RLock()
        self.open = opener or self._urlopen
        self.own_roots = None  # an SSL context with OWN_ROOTS only, built the first time the PC's stores fail (#81)
        os.makedirs(self.data, exist_ok=True)
        self.player = self._read("player.json", None)
        if self.player is None and legacy_dir:
            # (the first prototype kept the player beside this file: brought over once)
            old = os.path.join(legacy_dir, "player.json")
            try:
                with open(old, encoding="utf-8") as f:
                    self.player = json.load(f)
                self._write("player.json", self.player)
            except (OSError, ValueError):
                pass
        if self.player and self.player.get("server") != self.server:
            self.player = None          # (an identity on another server is not this one's)
        self.queue = self._read("queue.json", [])
        self.tries = {}
        if not isinstance(self.queue, list):
            self.queue = []

    # ---- files
    def _path(self, name):
        return os.path.join(self.data, name)

    def _read(self, name, default):
        try:
            with open(self._path(name), encoding="utf-8") as f:
                return json.load(f)
        except (OSError, ValueError):
            return default

    def _write(self, name, value):
        tmp = self._path(name + ".tmp")
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(value, f)
        os.replace(tmp, self._path(name))

    # ---- HTTP
    def call(self, method, path, body=None, auth=True, base=None):
        """(status, answer): status 0 when the server could not be reached. base: another server (stats)."""
        base = self.server if base is None else base
        if not base:
            return 0, {"error": "no board server is set (--server)"}
        headers = {"content-type": "application/json", "user-agent": "earth-rally-online/" + VERSION}
        if auth and self.player:
            headers["authorization"] = "Bearer %s:%s" % (self.player["id"], self.player["secret"])
        data = None if body is None else json.dumps(body).encode("utf-8")
        req = urllib.request.Request(base + path, data=data, method=method, headers=headers)
        try:
            with self.open(req, timeout=HTTP_TIMEOUT_S) as r:
                return r.status, json.loads(r.read().decode("utf-8") or "{}")
        except urllib.error.HTTPError as e:
            try:
                answer = json.loads(e.read().decode("utf-8") or "{}")
            except ValueError:
                answer = {}
            return e.code, {"error": answer.get("error") or "server answered %d" % e.code}
        except (urllib.error.URLError, OSError, ValueError) as e:
            return 0, {"error": "the server cannot be reached (%s)" % getattr(e, "reason", e)}

    def _urlopen(self, req, timeout):
        """urlopen with the PC's certificate stores, and again with OWN_ROOTS when those fail the check (#81).
        The PC's stores come first on every call, so a board that moves to another CA still works."""
        try:
            return urllib.request.urlopen(req, timeout=timeout)
        except urllib.error.URLError as e:
            if not isinstance(e.reason, ssl.SSLCertVerificationError):
                raise
            first = e.reason
        if self.own_roots is None:
            log.warning("the PC's certificates failed the check (%s): trying Earth Rally's own", first)
            self.own_roots = ssl.create_default_context(cadata=OWN_ROOTS)  # (two threads may both build it: harmless)
        try:
            return urllib.request.urlopen(req, timeout=timeout, context=self.own_roots)
        except urllib.error.HTTPError:
            raise  # (the server answered: nothing to do with certificates)
        except urllib.error.URLError as e:
            log.warning("with Earth Rally's own certificates too: %s", e.reason)
            code = getattr(e.reason, "verify_code", None)
            if isinstance(e.reason, ssl.SSLCertVerificationError) and code in CERT_DATE_CODES:
                raise urllib.error.URLError("the board's certificate looks %s: check your PC's date and time, and "
                                            "report it if they are right" % ("expired" if code == 10 else
                                                                             "not valid yet")) from e
            raise

    # ---- ops
    def hello(self, _req):
        return {"ok": True, "version": VERSION, "server": self.server or None, "stats": bool(self.stats_server),
                "player": {"name": self.player["name"]} if self.player else None, "queued": len(self.queue)}

    def register(self, req):
        name = req.get("name")
        with self.lock:
            if self.player:
                st, a = self.call("POST", "/v1/players/me", {"name": name})
                if st == 200:
                    self.player["name"] = a["name"]
                    self._write("player.json", self.player)
                elif self._forget_if_unknown(st, a):
                    return self.register(req)
            else:
                st, a = self.call("POST", "/v1/players", {"name": name}, auth=False)
                if st == 200:
                    self.player = {"id": a["id"], "secret": a["secret"], "name": a["name"], "server": self.server}
                    self._write("player.json", self.player)
        if st != 200:
            return {"ok": False, "error": a.get("error"), "offline": st == 0}
        return {"ok": True, "player": {"name": self.player["name"]}}

    def _forget_if_unknown(self, st, a):
        """The server no longer knows this player (401): forgotten, so a name picked next makes a new one."""
        if st == 401 and self.player:
            with self.lock:
                log.warning("the board does not know this player (%s): forgotten", a.get("error"))
                self.player = None
                try:
                    os.replace(self._path("player.json"), self._path("player.json.%d.old" % time.time()))
                except OSError:
                    pass
            return True
        return False

    def _need_player(self):
        return None if self.player else {"ok": False, "error": "pick a name for the leaderboard first", "noPlayer": True}

    def start(self, req):
        miss = self._need_player()
        if miss:
            return miss
        st, a = self.call("POST", "/v1/runs/start", {"stage": req.get("stage")})
        if self._forget_if_unknown(st, a):
            return {"ok": False, "error": "the board no longer knows you: pick a name again", "noPlayer": True}
        return self._answer(st, a)

    def submit(self, req):
        miss = self._need_player()
        if miss:
            return miss
        run = req.get("run")
        st, a = self.call("POST", "/v1/runs", run)
        if st == 0 or st >= 500 or st == 429:
            with self.lock:
                if len(self.queue) < QUEUE_MAX:
                    self.queue.append(run)
                    self._write("queue.json", self.queue)
            return {"ok": False, "queued": True, "error": a.get("error")}
        return self._answer(st, a)

    def board(self, req):
        body = {k: req.get(k) for k in ("stage", "board", "top", "n") if req.get(k) is not None}
        return self._answer(*self.call("POST", "/v1/boards", body))

    def report(self, req):
        return self._need_player() or self._answer(
            *self.call("POST", "/v1/reports", {"runId": req.get("runId"), "why": req.get("why")}))

    def stats(self, req):
        """The player's stats, as the game sends them: passed on to the stats server, never with the player's id."""
        events = req.get("events")
        if not isinstance(events, list) or not events or len(events) > STATS_MAX:
            return {"ok": False, "error": "no events, or too many", "status": 400}
        if not self.stats_server:
            return {"ok": False, "error": "this companion has no stats server", "offline": True}
        st, a = self.call("POST", "/v1/events", {"events": events}, auth=False, base=self.stats_server)
        if 200 <= st < 300:
            return {"ok": True}
        return {"ok": False, "error": a.get("error"), "status": st or None, "offline": st == 0}

    @staticmethod
    def _answer(st, a):
        if st == 200:
            a = dict(a)
            a["ok"] = True
            return a
        return {"ok": False, "error": a.get("error"), "status": st or None, "offline": st == 0}

    def flush_queue(self):
        """Send the runs that could not be sent: kept while the server cannot be reached, dropped once it answers.
        Each run stays in the queue (and its file) until it is answered, so a run queued meanwhile, or the companion
        stopping half way, loses none."""
        with self.lock:
            todo = list(self.queue)
        done = 0
        for run in todo:
            if not self.player:
                break
            st, a = self.call("POST", "/v1/runs", run)
            if st == 0 or st == 429:
                break                       # (still unreachable, or too soon: the rest wait too)
            if st >= 500:
                # (the server failing on this one run: the others still go; tried MAX_TRIES times, then dropped)
                key = json.dumps(run, sort_keys=True)[:200]
                self.tries[key] = self.tries.get(key, 0) + 1
                if self.tries[key] < self.MAX_TRIES:
                    continue
                log.warning("a queued run failed %d times on the server: dropped (%s)", self.MAX_TRIES, a.get("error"))
            elif st != 200:
                log.warning("a queued run was refused: %s", a.get("error"))
            with self.lock:
                if run in self.queue:
                    self.queue.remove(run)
                self._write("queue.json", self.queue)
            done += 1
        return done

    MAX_TRIES = 10

    OPS = ("hello", "register", "start", "submit", "board", "report", "stats")

    def handle(self, req):
        op = req.get("op") if isinstance(req, dict) else None
        if op not in self.OPS:
            return {"ok": False, "error": "unknown op %r" % (op,)}
        try:
            return getattr(self, op)(req)
        except Exception as e:      # (one bad request never stops the companion)
            log.exception("op %s failed", op)
            return {"ok": False, "error": "companion error: %s" % e}


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        board = self.server.board
        wlock = threading.Lock()

        def answer(req):
            out = board.handle(req)
            out["id"] = req.get("id") if isinstance(req, dict) else None
            line = (json.dumps(out) + "\n").encode("utf-8")
            with wlock:
                try:
                    self.wfile.write(line)
                    self.wfile.flush()
                except (OSError, ValueError):     # (the connection closed while the answer was on its way)
                    pass

        while True:
            line = self.rfile.readline(LINE_MAX + 1)
            if not line:
                return
            if len(line) > LINE_MAX:
                answer({"op": None})
                return
            try:
                req = json.loads(line.decode("utf-8"))
            except ValueError:
                continue
            # (each request on its own thread: a slow board answer never holds up the next request)
            threading.Thread(target=answer, args=(req,), daemon=True).start()


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    # (not on Windows: there SO_REUSEADDR lets a second companion share the port, each taking some connections)
    allow_reuse_address = os.name != "nt"


def serve(board, port):
    srv = Server(("127.0.0.1", port), Handler)
    srv.board = board

    def retry():
        while True:
            time.sleep(RETRY_S)
            if board.queue:
                sent = board.flush_queue()
                if sent:
                    log.info("sent %d queued run(s)", sent)
    threading.Thread(target=retry, daemon=True).start()
    return srv


def main(argv=None):
    ap = argparse.ArgumentParser(description="Earth Rally Leaderboards, beside the game")
    ap.add_argument("--port", type=int, default=DEFAULT_PORT)
    ap.add_argument("--server", default=DEFAULT_SERVER)
    ap.add_argument("--stats-server", default=DEFAULT_STATS)
    ap.add_argument("--data", default=os.path.join(os.path.expanduser("~"), ".earth_rally_online"))
    a = ap.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    board = Board(a.server, a.data, legacy_dir=os.path.dirname(os.path.abspath(__file__)), stats_server=a.stats_server)
    srv = serve(board, a.port)
    log.info("Earth Rally Leaderboards %s on 127.0.0.1:%d, board %s, stats %s, player %s", VERSION, a.port,
             board.server or "(none)", board.stats_server or "(none)",
             board.player["name"] if board.player else "(none yet)")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
