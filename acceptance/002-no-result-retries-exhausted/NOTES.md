# AT-2: no result, retries exhausted

Breadcrumb for "a turn ends on a structured result, not on the agent going
quiet". An agent that goes idle without posting gets a reminder prompt
(`no_result_retries: 2`, so three turns in all), then the run ends blocked
with reason `no_result`. No `step.reported` is ever recorded.
