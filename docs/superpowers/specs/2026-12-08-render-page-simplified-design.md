# Render page, simplified — design

*2026-12-08. Replaces the chapter picker of the render-queue round (filter chips, quick selections,
"3-7, 10" ranges).*

## Why

Scott: "the section to render page is so confusing and has so many knobs that don't seem to make
sense at all." The page had two rows of look-alike buttons with different jobs: filter chips (All ·
To Do · Needs Attention · Rendered · In Progress · Excluded) changed what was *shown*, and a second
row (To Do · Needs Attention · All · None · Invert · a range field and its Select button) changed what
was *selected*; To Do and Needs Attention appeared in both. On top: Select All per group, a line of
keyboard tips, a Words and a Length column, a footer repeating the summary.

## What it becomes

**What to render** — the page starts with the jobs people come for, as three choices:

* *The N chapters still to do* — included, never rendered, in no render yet (as before: the default).
* *The N that need attention* — the last render failed, paragraphs failed the speech check, or the file
  is gone (and no render has them already).
* *Choose chapters* — pick any.

A choice only appears when it has chapters; each says which ("Chapters 7–8 and A") and how long. When
every chapter is rendered and fine, only *Choose chapters* is left, with a line saying so.

**The list** stays (it shows each chapter's state, plays rendered ones and explains failures), simpler:
checkbox · number · title · length · state (with ▶ and ⓘ). Clicking a checkbox switches to *Choose
chapters* and keeps what was ticked. Sections left out on the Chapters tab sit in one collapsed group at
the end. One search field (shown for books with more than 12 sections). ⇧-click ranges and ↑↓/space
still work, without the tips line.

**Removed:** the filter chips, the quick-selection row (All, None, Invert, the range field), Select All
per group, the Words column, the column header and the footer (the summary on the right has it).

**Style panel:** a take's settings show Voice, Expressiveness and Direction; pauses, chapter titles, cue
types and where it was tuned go under *Details*. The summary drops Words; the closing note is one line.

## Approaches considered

1. Keep the controls, relabel and regroup them: still two ways to do each thing. Rejected.
2. **Lead with the three jobs, keep a plain list (chosen).**
3. Hide the list until *Choose chapters*: tidiest, but you lose the chapter states and play buttons that
   tell you what the choices mean. Rejected.

## Calls made by the builder

* The search field appears only for books with more than 12 sections.
* In *Choose chapters* the list header says "Tick the chapters to render · ⇧-click ticks a range" and offers
  *Clear* (ticking 20 boxes off one by one is the one chore the old *None* button saved).
* A chapter that is both still to do and needs attention (its first render failed) counts in both.
* `ChapterFilter`'s *To Do* rule stays the definition of "still to do"; `ChapterRange` goes (nothing
  uses it).
