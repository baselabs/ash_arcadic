# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

[
  retry: false,
  tools: [
    {:doctor, false},
    {:sobelow, "mix sobelow --exit --private --no-router"},
    {:check_cheat_sheets,
     command:
       "mix spark.cheat_sheets --check --extensions AshArcadic.DataLayer,AshArcadic.Replicant"},
    {:check_formatter,
     command: "mix spark.formatter --check --extensions AshArcadic.DataLayer,AshArcadic.Replicant"},
    # The docs alias regenerates the cheat sheets, so check them before it can write.
    {:ex_doc, command: "mix docs --warnings-as-errors", deps: [:check_cheat_sheets]},
    {:reuse, command: ["pipx", "run", "--spec", "reuse[charset-normalizer]==6.3.0", "reuse", "lint", "-q"]}
  ]
]
