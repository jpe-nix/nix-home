# A clone and a linked worktree refuse what the repo's checks refuse, and a
# clone with its own hook files runs those checks once. A repository with one of
# our remotes also refuses what the shared checks refuse.
{ pkgs, lib }:
let
  events = [
    "pre-commit"
    "pre-push"
  ];
  git = import ../modules/home-manager/git/config.nix {
    inherit lib pkgs;
    config = { };
    commitMessagePattern = ".*";
    userConfig = import ./user-defaults.nix;
    gitAliases = { };
  };
  checksFor = prefix: {
    repos = [
      {
        repo = "local";
        hooks = map (event: {
          id = event;
          name = "${prefix}${event}";
          language = "pygrep";
          entry = "BAD-${prefix}${event}";
          files = "^file$";
          stages = [ event ];
        }) events;
      }
    ];
  };
  # Stands in for the fetch of the shared files, because a build has no network.
  nix = pkgs.writeShellScriptBin "nix" "test ! -e \"$HOME/offline\" && echo ${
    pkgs.linkFarm "shared-checks" (
      lib.genAttrs' [ "shared" "ansible" "opentofu" ] (
        name:
        lib.nameValuePair "precommit/${name}.yaml" (
          pkgs.writeText name (builtins.toJSON (checksFor "${name}-"))
        )
      )
      // {
        "scripts/disclosure-push-scan.sh" =
          pkgs.writeText "disclosure-push-scan.sh" "test $# = 2 && ! grep BAD-ref";
      }
    )
  }";
  gitconfig = lib.generators.toGitINI (
    {
      inherit (git.settings) hook;
    }
    // {
      includeIf = lib.listToAttrs (
        map (
          include:
          lib.nameValuePair include.condition {
            path = "${pkgs.writeText "include" (lib.generators.toGitINI include.contents)}";
          }
        ) git.includes
      );
    }
  );
in
pkgs.runCommand "git-hooks"
  {
    nativeBuildInputs = [
      pkgs.git
      pkgs.pre-commit
      nix
    ];
  }
  ''
    export HOME=$PWD
    cp ${pkgs.writeText "gitconfig" gitconfig} .gitconfig
    chmod +w .gitconfig
    git config --global user.name test
    git config --global user.email test@example.com

    commit() { echo "$1 $((n += 1))" > file && git add file && git commit -m "feat: test" > "$HOME/log" 2>&1; }
    push() { git push origin "HEAD:refs/heads/$1" > "$HOME/log" 2>&1; }
    refuses() {
      if "$@"; then echo "accepted: $*"; exit 1; fi
      cat "$HOME/log"
      test "$(grep -c 'pre-.*Failed' "$HOME/log")" = 1
    }

    git init -q --bare remote.git
    git init -q clone && cd clone
    git remote add origin ../remote.git
    commit BAD-pre-commit

    cp ${pkgs.writeText "checks" (builtins.toJSON (checksFor ""))} .pre-commit-config.yaml
    git add .pre-commit-config.yaml
    refuses commit BAD-pre-commit
    commit BAD-pre-push
    refuses push new
    commit fixed
    push new
    git push -q origin --delete new

    git worktree add -q --detach ../linked && cd ../linked
    refuses commit BAD-pre-commit
    commit BAD-pre-push
    refuses push linked

    pre-commit install ${lib.concatMapStringsSep " " (event: "--hook-type ${event}") events}
    refuses commit BAD-pre-commit
    commit BAD-pre-push
    refuses push linked

    commit BAD-shared-pre-commit
    git remote add github https://github.com/jpe-nix/example.git
    refuses commit BAD-shared-pre-commit
    commit BAD-ansible-pre-push
    push plain
    commit BAD-shared-pre-push
    refuses push shared
    commit BAD-pre-push
    refuses push own
    commit fixed
    if git push origin HEAD:refs/heads/first HEAD:refs/heads/BAD-ref; then echo "accepted a bad second ref"; exit 1; fi
    git push origin HEAD:refs/heads/first HEAD:refs/heads/second
    git remote set-url github git@github.com:jpe-ansible/example.git
    commit BAD-ansible-pre-push
    refuses push ansible
    git remote set-url github https://github.com/jpe-opentofu/tf-example.git
    commit BAD-opentofu-pre-push
    refuses push opentofu

    PATH=${pkgs.writeShellScriptBin "pre-commit" "exit 1"}/bin:$PATH commit other-pre-commit-on-path

    touch "$HOME/offline"
    if commit offline; then echo "accepted without the shared checks"; exit 1; fi
    grep '^Refused: the checks that CI runs could not be fetched' "$HOME/log"
    touch $out
  ''
