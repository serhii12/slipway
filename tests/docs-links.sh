#!/usr/bin/env bash
# Fails on a relative link to a file that git does not track, and on a #heading
# that the target file does not have. It checks every tracked Markdown file and
# llms.txt. It opens no web link. Needs git and perl.
# shellcheck disable=SC2016 # The backticks belong to Markdown.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# A git hook sets these. The git commands below would then use the wrong repo.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

cat >"$WORK/links.pl" <<'PERL'
use strict; use warnings; use utf8;
use open qw(:std :encoding(UTF-8));
use Encode qw(decode);

# git gives the names, because a Mac also finds a file whose case is wrong.
my @files = map { decode("UTF-8", $_) } split /\0/, do { local $/; open my $git, "-|:raw", qw(git ls-files -z) or die; <$git> };
my (%file, %dir);
for my $path (@files) {
  $file{$path} = 1;
  my $parent = $path;
  $dir{$parent} = 1 while $parent =~ s{/[^/]*\z}{};
}
$dir{""} = 1;

# Blanks a part and keeps its line breaks, so every line number stays right.
sub blank { my $text = shift; $text =~ s/[^\n]//g; $text }

# Text without front matter, code blocks and comments. GitHub makes no link or
# heading from those.
sub markdown {
  my ($path) = @_;
  open my $in, "<", $path or die "docs-links: cannot read $path: $!\n";
  my $text = do { local $/; <$in> } // "";
  $text =~ s/\r\n/\n/g;
  $text =~ s/\A(---\n.*?\n---\n)/blank($1)/se;
  my ($fence, @lines) = ("");
  for my $line (split /\n/, $text, -1) {
    if ($fence) {
      my $mark = quotemeta substr $fence, 0, 1;
      my $length = length $fence;
      $fence = "" if $line =~ /^[\s>]*(?:$mark){$length,}\s*$/;
      $line = "";
    } elsif ($line =~ /^[\s>]*(?:[-*+]\s+|\d+[.)]\s+)*(`{3,}(?=[^`]*$)|~{3,})/) {
      $fence = $1;
      $line = "";
    }
    push @lines, $line;
  }
  $text = join "\n", @lines;
  # The mark holds the place, because GitHub keeps the space before a comment
  # in a heading. slug() drops it.
  $text =~ s/(<!--.*?-->)/"\1" . blank($1)/gse;
  return $text;
}

my $code = qr/(?<![`\\])(`+)(?!`)((?:(?!\n[ \t]*\n).)+?)(?<!`)\g{-2}(?!`)/s;

# The rules of GitHub: take the rendered text, make it lowercase, drop all but
# letters, digits, marks, underscores, hyphens and spaces, and turn each space
# into a hyphen. A second heading with the same result gets -1, then -2.
sub slug {
  my ($text) = @_;
  my @code;
  # Before the parts go: GitHub keeps the space next to an image as a hyphen.
  $text =~ s/^\s+|\s+$//g;
  $text =~ s/$code/push @code, $2; "\0" . $#code . "\0"/ge;
  $text =~ s/!\[[^\]]*\]\([^)]*\)//g;
  $text =~ s/\[([^\]]*)\](?:\([^)]*\)|\[[^\]]*\])/$1/g;
  $text =~ s/<[^>]*>//g;
  $text =~ s/(?<![\p{L}\p{N}_])(_{1,2})(?=\S)(.+?)(?<=\S)\1(?![\p{L}\p{N}_])/$2/g;
  $text =~ s/\0(\d+)\0/$code[$1]/g;
  $text = lc $text;
  $text =~ s/[^\p{L}\p{M}\p{N}\p{Pc}\- ]//g;
  $text =~ tr/ /-/;
  return $text;
}

my %anchors;
sub anchors {
  my ($path) = @_;
  return $anchors{$path} if $anchors{$path};
  my ($text, %seen, %count) = (markdown($path));
  while ($text =~ m{
      ^[ ]{0,3}\#{1,6}[ \t]+(.*?)(?:[ \t]+\#+)?[ \t]*$
    | ^(?![ \t]*(?:[-*+>|#]|\d+[.)]))[ ]{0,3}(\S.*)\n[ ]{0,3}(?:=+|-+)[ \t]*$
    | <h[1-6]\b[^>]*>((?s:.*?))</h[1-6]>
  }gmx) {
    my $base = slug($1 // $2 // $3);
    my $name = $base;
    $name = $base . "-" . ++$count{$base} while $seen{$name};
    $seen{$name} = 1;
  }
  $text =~ s/$code/blank($&)/ge;
  # GitHub makes these ids lowercase. A link finds them in either case.
  $seen{$1} = $seen{lc $1} = 1 while $text =~ /<[a-z][^>]*\s(?:id|name)="([^"]+)"/gi;
  return $anchors{$path} = \%seen;
}

my ($links, $bad) = (0, 0);
sub check {
  my ($path, $line, $target) = @_;
  return if $target eq "" || $target =~ m{^(?:[a-z][a-z0-9+.-]*:|//)}i;
  $links++;
  my $error = sub { print "$path:$line links to $target. $_[0]\n"; $bad = 1; };
  my ($to, $anchor) = $target =~ /^([^#]*)(?:#(.*))?$/s;
  $to =~ s/\?.*//s;
  for ($to, $anchor) {
    next unless defined;
    utf8::encode($_); s/%([0-9A-Fa-f]{2})/chr hex $1/ge; $_ = decode("UTF-8", $_);
  }
  my $found = $path;
  if ($to ne "") {
    my @parts = $to =~ m{^/} ? () : split m{/}, $path;
    pop @parts;
    for my $part (split m{/}, $to) {
      next if $part eq "" || $part eq ".";
      if ($part ne "..") { push @parts, $part; next; }
      return $error->("That is outside the repo.") unless @parts;
      pop @parts;
    }
    $found = join "/", @parts;
    return $error->("Git tracks no such file or folder.") unless $file{$found} || $dir{$found};
  }
  return if !defined $anchor || $anchor eq "";
  if ($found !~ /\.md$/) {
    $error->("Only a Markdown file has headings.") unless $file{$found} && $anchor =~ /^L\d+(?:-L\d+)?$/;
    return;
  }
  $error->("$found has no such heading.") unless anchors($found)->{$anchor};
}

my @docs = grep { /\.md$/ || $_ eq "llms.txt" } @files;
# An empty list would check nothing and pass.
die "docs-links: git tracks no Markdown file here.\n" unless @docs;
for my $path (@docs) {
  my $text = markdown($path);
  $text =~ s/$code/blank($&)/ge;
  while ($text =~ m{
      \]\(\s*(?:<([^>\n]*)>|((?:[^\s()\\]|\\.|\((?:[^\s()]*)\))*))(?:\s+(?:"[^"]*"|'[^']*'|\([^)]*\)))?\s*\)
    | ^[ ]{0,3}\[[^\]\n]+\]:[ \t]*(?:<([^>\n]*)>|(\S+))
    | <[a-z][^>]*?\s(?:href|src|srcset)="([^"\s]*)
  }gmxi) {
    my $target = $1 // $2 // $3 // $4 // $5;
    my $line = 1 + (substr($text, 0, $-[0]) =~ tr/\n//);
    check($path, $line, $target);
  }
}
printf "%d relative links in %d files checked.\n", $links, scalar @docs unless $bad;
exit $bad;
PERL

fail() { echo "FAIL: $*" >&2; exit 1; }
check() { (cd "$1" && perl "$WORK/links.pl"); }

# A checker that finds nothing looks the same as good docs, so it first has to
# pass and fail on files with known links.
mkdir -p "$WORK/repo/docs"
cd "$WORK/repo"
git init -q .
echo x >"docs/a file.txt"
cat >docs/other.md <<'MD'
---
name: not a heading
---
# The `app-database.sh` & `<app>`'s _first_ step, v1.2!
## Same
## Same
## snake_case name ##
Under
-----
<a id="by-hand"></a>
## [Linked](x.txt) — text
## Über uns
## Logo ![x](x.txt)
## Note <!-- why -->
```md
## In a block
```
MD
sed -i.bak 's/(x.txt)/(other.md)/g' docs/other.md && rm docs/other.md.bak
cat >README.md <<'MD'
# Top
[a](docs/other.md#the-app-databasesh--apps-first-step-v12) [b](docs/other.md#same) [c](docs/other.md#same-1)
[d](docs/other.md#snake_case-name) [e](docs/other.md#under) [f](docs/other.md#by-hand) [g](docs/other.md#linked--text)
[h](docs/other.md#%C3%BCber-uns) [i](#top) [j](docs) [k](docs/) [l](<docs/a file.txt>) [m](docs/a%20file.txt "title")
[n](https://example.com/none#x) [o](mailto:a@example.com) [p](/docs/other.md) [q](docs/a%20file.txt#L1)
[s](docs/other.md#logo-) [t](docs/other.md#note-)
`[code](none.md)` <!-- [comment](none.md) --> <img src="docs/other.md">
1. A list
   ```sh
   [block](none.md)
   ```
[r]: docs/other.md#same
MD
git add -A
check . >"$WORK/out" || { cat "$WORK/out" >&2; fail "refused good links"; }
echo "ok - every kind of good link passes"

broken() { # broken LINE REASON
  printf '# Top\n\n%s\n' "$1" >README.md
  if check . >"$WORK/out"; then fail "accepted $1"; fi
  grep -qF "README.md:3 links to " "$WORK/out" || { cat "$WORK/out" >&2; fail "gave the wrong place for $1"; }
  grep -qF "$2" "$WORK/out" || { cat "$WORK/out" >&2; fail "gave another reason for $1"; }
}
broken '[a](none.md)' 'no such file'
broken '[a](Docs/other.md)' 'no such file'
broken '[a](../other.md)' 'outside the repo'
broken '[`a`](none.md "title")' 'no such file'
broken '[a]: none.md' 'no such file'
broken '<a href="none.md">a</a>' 'no such file'
broken '<source srcset="none.svg">' 'no such file'
broken '[a](#none)' 'no such heading'
broken '[a](docs/other.md#same-2)' 'no such heading'
broken '[a](docs/other.md#Same)' 'no such heading'
broken '[a](docs/other.md#in-a-block)' 'no such heading'
broken '[a](docs/other.md#name-not-a-heading)' 'no such heading'
broken '[a](docs#top)' 'Only a Markdown file'
touch docs/new.md
broken '[a](docs/new.md)' 'no such file'
echo "ok - a missing file, a wrong case and a missing heading fail, with file and line"

check "$ROOT" || fail "the docs have broken links"
echo "all docs-links tests passed"
