# Git Configuration Module
#
# Programs.git settings for home-manager.
# Imported by common.nix
{
  config,
  lib,
  pkgs,
  commitMessagePattern,
  userConfig,
  gitAliases,
}:

{
  enable = true;

  # Global ignore patterns (written to the XDG global excludes file).
  # `.worktrees/` is where a linked worktree belongs. The per-tool paths below
  # are written by tools that hardcode their own location and offer no setting
  # to move it. `.omo/` is per-session runtime state from the omo agent.
  # `.claude/*.local.md` holds per-machine plugin rules that must not be committed.
  ignores = [
    ".worktrees/"
    ".omo/"
    ".claude/worktrees/"
    ".claude/*.local.md"
    ".claude-wt/"
    ".gemini/worktrees/"
    ".gemini/antigravity-cli/worktrees/"
  ];

  # Per-host modules can select their signing format and key.
  # NOTE: Key ID is a public identifier, not the private key (safe to commit)
  signing = {
    format = lib.mkDefault "openpgp";
    key = lib.mkDefault userConfig.gpg.signingKey;
    signByDefault = true; # Enforced by security policy
  };

  # Repositories under ~/orca/ (Orca's workspace root) skip the commit-subject
  # hook; the rest of the global config still applies there.
  includes = [
    {
      condition = "gitdir:~/orca/";
      contents.hook.commit-subject.enabled = false;
    }
  ]
  # The checks our repositories share, from the files their CI runs, at the same
  # major tag. Nix keeps the answer for an hour and uses the last one offline.
  # Git picks a repository by its remote, so foreign and throw-away repositories
  # have none.
  ++
    lib.concatMap
      (
        {
          name,
          source,
          events,
          repos,
        }:
        let
          fetch = "SHARED_CHECKS=$(nix eval --impure --raw --expr '(builtins.fetchTree \"${source}\").outPath' </dev/null) || { echo 'Refused: the checks that CI runs could not be fetched from ${source}, and no earlier copy is here. Connect to the network and try again.' >&2; exit 1; }; export SHARED_CHECKS; ";
        in
        lib.mapCartesianProduct
          (
            { host, repo }:
            {
              condition = "hasconfig:remote.*.url:${host}${repo}";
              contents.hook =
                lib.listToAttrs (
                  map (
                    event:
                    lib.nameValuePair "${name}-${event}" {
                      inherit event;
                      command = "${fetch}${pkgs.pre-commit}/bin/pre-commit hook-impl --config=\"$SHARED_CHECKS/precommit/${name}.yaml\" --hook-type=${event} --hook-dir=/dev/null --";
                    }
                  ) events
                )
                # pre-commit hands a hook the first pushed ref only; Git gives its own hooks every one.
                // lib.optionalAttrs (name == "shared") {
                  push-disclosure = {
                    event = "pre-push";
                    command = "${fetch}bash \"$SHARED_CHECKS/scripts/disclosure-push-scan.sh\"";
                  };
                };
            }
          )
          {
            host = [
              "https://github.com/"
              "git@github.com:"
            ];
            repo = repos;
          }
      )
      [
        {
          name = "shared";
          source = "github:JacobPEvans/.github/v1";
          events = [
            "pre-commit"
            "pre-push"
          ];
          repos = [
            "JacobPEvans/**"
            "JacobPEvans-ai/**"
            "dryvist/**"
            "jpe-*/**"
          ];
        }
        {
          name = "ansible";
          source = "github:jpe-ansible/.github/v0";
          events = [ "pre-push" ];
          repos = [
            "dryvist/ansible-*"
            "jpe-ansible/**"
          ];
        }
        {
          name = "opentofu";
          source = "github:JacobPEvans/.github/v1";
          events = [ "pre-push" ];
          repos = [
            "JacobPEvans/tofu-*"
            "dryvist/tofu-*"
            "jpe-*/tf-*"
            "jpe-*/tofu-*"
          ];
        }
      ];

  # All git settings (new unified syntax)
  settings = {
    # User identity
    user = {
      name = userConfig.user.fullName;
      inherit (userConfig.user) email;
    };

    # Core settings
    core = {
      inherit (userConfig.git) editor;
      autocrlf = "input"; # LF on commit, unchanged on checkout (Unix-style)
      whitespace = "trailing-space,space-before-tab"; # Highlight whitespace issues
      # core.hooksPath intentionally NOT set globally. Setting it makes
      # `pre-commit install` (cachix/git-hooks.nix installationScript) refuse
      # to install per-repo hooks with "Cowardly refusing to install hooks
      # with core.hooksPath set". The hooks below work beside per-repo ones.
    };

    init = { inherit (userConfig.git) defaultBranch; };

    # Hooks from git's configuration run in every clone and worktree, without a
    # setup step and without core.hooksPath (see core above).
    #
    # pre-commit and pre-push run the repo's .pre-commit-config.yaml. A clone
    # with its own hook file for the event (`pre-commit install`) uses that one.
    # The absolute path keeps a dev shell whose `pre-commit` is prek out: prek
    # refuses /dev/null as the hook directory.
    # Git refuses a hook that has the name of an event, hence the prefix.
    hook =
      lib.genAttrs' [ "pre-commit" "pre-push" ] (
        event:
        lib.nameValuePair "repo-${event}" {
          inherit event;
          command = "test ! -e .pre-commit-config.yaml || test -e \"$(git rev-parse --git-path hooks/${event})\" || ${pkgs.pre-commit}/bin/pre-commit hook-impl --config=.pre-commit-config.yaml --hook-type=${event} --hook-dir=/dev/null --";
        }
      )
      // {
        # The subject regex is the org ruleset's own copy (commitMessagePattern,
        # see the tofu-github input in flake.nix); every other gitlint rule is
        # ignored. gitlint skips merge, fixup and squash commits.
        commit-subject = {
          event = "commit-msg";
          command = "${pkgs.gitlint}/bin/gitlint --ignore T1,T2,T3,T4,T5,T6,T8,B1,B2,B3,B4,B5,B6,B7,B8 -c ${pkgs.lib.escapeShellArg "title-match-regex.regex=${commitMessagePattern}"} --msg-filename";
        };
      };

    # Pull behavior - rebase keeps history linear when using plain git pull.
    pull.rebase = true;

    # Rebase behavior - preserve related local branches and include open changes.
    rebase = {
      updateRefs = true;
      autoStash = true;
    };

    # Push behavior
    push = {
      autoSetupRemote = true; # Auto-track remote branches
      default = "current"; # Push current branch to same-named remote
    };

    # Fetch behavior
    fetch = {
      prune = true; # Auto-remove deleted remote branches
      # No pruneTags: it adds an unforced tag refspec, so a floating release tag (v8)
      # moved upstream aborts every fetch and pull with "would clobber existing tag".
    };

    # Keep origin/HEAD aligned with the remote default branch on every fetch.
    remote.origin.followRemoteHEAD = "always";

    # Git Town workflow defaults. No global main-branch: each repo sets its own
    # (develop on git-flow repos), so an unset repo fails instead of branching from main.
    git-town = {
      perennial-regex = "^(main|develop)$";
      sync-tags = false; # Sync would run `fetch --tags`, which rejects a moved floating tag
      ship-strategy = "api";
    };

    # Merge & diff improvements
    merge = {
      conflictstyle = "diff3"; # Show original in conflicts (easier resolution)
      ff = "only"; # Only fast-forward merges (use rebase for others)

      # flake.lock has no safe text merge; require explicit regeneration.
      flakelock = {
        name = "Require explicit flake.lock regeneration";
        driver = "${config.home.homeDirectory}/.local/bin/git-merge-flakelock %O %A %B";
      };
    };
    diff = {
      algorithm = "histogram"; # Better diff algorithm than default
      colorMoved = "default"; # Highlight moved lines in different color
      mnemonicPrefix = true; # Use i/w/c/o instead of a/b in diffs
    };

    # Rerere - remember merge conflict resolutions
    rerere = {
      enabled = true; # Remember how you resolved conflicts
      autoupdate = true; # Auto-stage rerere resolutions
    };

    # Sign all tags (security policy)
    tag.gpgSign = true;

    # Helpful features
    help.autocorrect = 10; # Auto-correct typos after 1 second
    status.showStash = true; # Show stash count in git status
    log.date = "iso"; # Use ISO date format in logs
    branch = {
      sort = "-committerdate"; # Sort branches by recent commits
      # Track the start point only when it has the branch's own name, so Git Town never
      # takes origin/develop for a feature branch's own remote branch.
      autoSetupMerge = "simple";
    };

    # Git aliases - see git-aliases.nix for full list
    alias = gitAliases;
  };
}
