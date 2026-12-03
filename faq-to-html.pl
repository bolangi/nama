#!/usr/bin/env perl
use v5.20;
use strict;
use warnings;
use utf8;
use Encode qw(decode FB_CROAK);
use Cwd qw(abs_path);

# Usage: perl faq-to-html.pl FAQ.txt [FAQ.html]
# UTF-8 input: first paragraph = title; Q: = question; H: = answer heading.
# Questions and headings may wrap onto subsequent lines; end with a blank line.
# Answers: blank-separated paragraphs, * bullets, four-space/tab-indented code.
# Markers must start in column one. HTML in the source is displayed literally.
# With no output filename, write HTML to standard output.

@ARGV >= 1 and @ARGV <= 2
    or die "Usage: perl $0 INPUT.txt [OUTPUT.html]\n";
my ($input, $output) = @ARGV;
if (defined $output and -e $output) {
    abs_path($input) ne abs_path($output)
        or die "Input and output must be different files\n";
}
open my $in, '<:raw', $input or die "Cannot read $input: $!\n";
my $source = do { local $/; <$in> };
close $in or die "Cannot close $input: $!\n";
$source = decode('UTF-8', $source, FB_CROAK);
$source =~ s/\A\x{FEFF}//;
$source =~ s/\r\n?/\n/g;
$source =~ s/^[ \t]+$//mg;

my ($title, @sections) = split /^Q:[ \t]*/m, $source;
$title = prose($title);
length $title or die "The first paragraph must contain a title\n";
@sections or die "No questions found; start each question with Q: in column one\n";

my $html = '';
for my $index (0 .. $#sections) {
    my ($question, $answer) = split /\n\n+/, $sections[$index], 2;
    $question = prose($question);
    length $question and defined $answer and $answer =~ /\S/
        or die "Question " . ($index + 1) . " needs question text, a blank line and an answer\n";
    my $safe_question = escape_html($question);
    $html .= qq{<details>\n<summary><span class="toggle" aria-hidden="true"></span><h2>$safe_question</h2></summary>\n<div class="answer">\n};
    $html .= render_answer($answer);
    $html .= "</div>\n</details>\n";
}

my $safe_title = escape_html($title);
my $document = <<'HTML';
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
HTML
$document .= "<title>$safe_title</title>\n";
$document .= <<'HTML';
<style>
  :root { color-scheme: light dark; }
  body { max-width: 48rem; margin: 2rem auto; padding: 0 1rem;
		 font: 1rem/1.6 "Liberation Sans", Arial, sans-serif; }
  h1 { line-height: 1.2; }
  details { border-bottom: 1px solid #888; padding: .85rem 0; }
  summary { display: flex; gap: .75rem; align-items: baseline;
            cursor: pointer; list-style: none; }
  summary::-webkit-details-marker { display: none; }
  summary h2 { margin: 0; font-size: 1rem; line-height: inherit; color: blue; }
  summary:focus-visible { outline: 2px solid currentColor; outline-offset: 4px; }
  .toggle { flex: 0 0 1rem; text-align: center; }
  .toggle::before { content: "+"; }
  details[open] .toggle::before { content: "−"; }
  .answer { margin-left: 1.75rem; }
  h3 { font-size: 1rem; margin-bottom: .25rem; }
  li + li { margin-top: .75rem; }
  pre { overflow-x: auto; padding: .75rem; }
</style>
</head>
<body>
<main>
HTML
$document .= "<h1>$safe_title</h1>\n$html</main>\n</body>\n</html>\n";

if (defined $output) {
    open my $out, '>:encoding(UTF-8)', $output or die "Cannot write $output: $!\n";
    print {$out} $document or die "Cannot write $output: $!\n";
    close $out or die "Cannot close $output: $!\n";
} else {
    binmode STDOUT, ':encoding(UTF-8)';
    print $document or die "Cannot write HTML: $!\n";
}

sub prose {
    my ($text) = @_;
    $text =~ s/\s+/ /g;
    $text =~ s/^ | $//g;
    return $text;
}

sub escape_html {
    my ($text) = @_;
    $text =~ s/&/&amp;/g;
    $text =~ s/</&lt;/g;
    $text =~ s/>/&gt;/g;
    $text =~ s/"/&quot;/g;
    $text =~ s/'/&#39;/g;
    return $text;
}

sub render_answer {
    my @lines = split /\n/, $_[0];
    my ($result, $in_list) = ('', 0);
    my $close_list = sub {
        if ($in_list) { $result .= "</ul>\n"; $in_list = 0; }
    };
    while (@lines) {
        my $line = shift @lines;
        next if $line =~ /^\s*$/;
		if ($line =~ /^\s*<\/?div\b[^>]*>\s*$/) {
			$close_list->();
			$result .= "$line\n";
			next;
		}
        if ($line =~ /^(?:\t| {4})/) {
            $close_list->();
            my @code = ($line);
            push @code, shift @lines while @lines and $lines[0] =~ /^(?:\t| {4})/;
            s/^(?:\t| {4})// for @code;
            $result .= '<pre><code>' . escape_html(join "\n", @code) . "</code></pre>\n";
            next;
        }
        my $heading = $line =~ s/^H:[ \t]*//;
        my $bullet = 0;
        $bullet = $line =~ s/^\*[ \t]+// unless $heading;
        my @text = ($line);
        while (@lines and $lines[0] =~ /\S/
            and $lines[0] !~ /^(?:H:|\*[ \t]|\t| {4})/) {
            push @text, shift @lines;
        }
        my $text = escape_html(prose(join " ", @text));
        if ($bullet) {
            unless ($in_list) { $result .= "<ul>\n"; $in_list = 1; }
            $result .= "<li>$text</li>\n";
        } else {
            $close_list->();
            my $tag = $heading ? 'h3' : 'p';
            $result .= "<$tag>$text</$tag>\n";
        }
    }
    $close_list->();
    return $result;
}
