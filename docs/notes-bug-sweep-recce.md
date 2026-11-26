# Bug sweep: auto recce, menus, dressing, online, perf (fix/sweep-recce)

One line per item from `docs/plan-bug-sweep.md`.

- H60: a submit with no answer in 20 s is now kept (`timedOut`) and sent again every 30 s while connected; the board refuses a token used twice (worker 409 "this run was sent already"), which a resend takes as sent. Test: test_online.
