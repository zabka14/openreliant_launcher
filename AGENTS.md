# Notes for coding agents

[CONTRIBUTING.md](CONTRIBUTING.md) holds the project's conventions: follow it in full, and
OpenReliant's own [CONTRIBUTING.md](https://github.com/OpenReliant/openreliant/blob/main/CONTRIBUTING.md)
where this one points to it. These notes add how the maintainer works with an agent.

- **Starting an issue.** Begin with `gh issue view N --comments`, and read the issues that block
  it and the comments on related closed issues too. Work on an issue only once the issues that
  block it are closed.
- **Trying a change.** When the maintainer tries a change, build and launch the launcher right
  away. Once they are happy with it, run the checks and commit.
- **Pull requests.** Once a first version of the launcher is in place: push the feature branch and
  open the pull request when the change is ready. The maintainer merges it. See one pull request
  merged before starting the next feature. Until then, changes can go straight to `main`.
- **Attribution.** Commits and pull requests carry the maintainer's git identity alone. End commit
  messages and pull request bodies with their content, leaving out trailers such as
  `Co-Authored-By` and "Generated with" footers.
- **Gaps.** File an issue for each gap you leave, under its milestone, and name the issues in your
  reply.
- **The game's files.** Never commit a file from the game, or anything read or made from one: disc
  images, archives, pictures and sounds read from a disc, logs of a real install. Tests build their
  inputs by hand.
- **Private details.** Keep names, paths of the maintainer's machine and private links out of the
  code, the docs, the issues and the pull requests.
- **Plain English.** Write docs, comments, messages, issues, pull requests and replies in plain,
  simple technical English, the way you would explain the code to a colleague: normal word order,
  common words, short sentences.
- **Replies.** Use the docs' punctuation in replies too: no em or en dashes.
- **Disk space.** `.zig-cache` grows by gigabytes; delete it when the disk fills.
