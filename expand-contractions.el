;;; expand-contractions.el --- Expand English contractions in buffers and files -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Blaine Mooers

;; Author: Blaine Mooers <blaine-mooers@ou.edu>
;; Maintainer: Blaine Mooers <blaine-mooers@ou.edu>
;; Version: 0.1.3
;; Package-Requires: ((emacs "27.1"))
;; Keywords: wp, convenience
;; URL: https://github.com/MooersLab/expand-contractions-el
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; `expand-contractions' replaces English contractions such as "don't",
;; "they'll" and "couldn't've" with their expanded forms ("do not",
;; "they will", "could not have").  It works without prompting, so a
;; whole buffer of dictated or Grammarly-edited prose can be cleaned up
;; with one command.
;;
;; Features:
;;
;; - Case is preserved: don't -> do not, Don't -> Do not, DON'T -> DO NOT.
;; - Curly quotes are converted to straight quotes first (configurable).
;; - Ambiguous forms are resolved from the next word: "he's been" ->
;;   "he has been", "I'd gone" -> "I had gone", "I'd go" -> "I would go".
;; - Code and markup are protected in LaTeX, Markdown, Quarto and Org
;;   files (source blocks, inline code, comments, URLs, citation keys).
;; - Works on the region, the buffer, a file on disk that is not
;;   visited, every supported file in a directory, or marked files in
;;   Dired.  A batch entry point supports use from the shell.
;; - The contraction table is a plain CSV file that users can edit or
;;   replace, plus a Customize variable for personal additions.
;;
;; Quick start:
;;
;;   (require 'expand-contractions)
;;   (global-set-key (kbd "C-c e") expand-contractions-command-map)
;;
;; Then press C-c e b to expand all contractions in the current buffer.
;; See README.org for a full tutorial.
;;
;; How the code is organized:
;;
;; The sections below follow the path that the text takes.
;;
;; - Customization: the user options.
;; - Small helpers: wording of messages and capitalization.
;; - Contraction table: read the CSV file into a hash table and build
;;   one regexp that matches every contraction.
;; - Kinds of file: decide whether the text is Org, Markdown, LaTeX or
;;   plain text.
;; - Protected regions: find the code and markup that must not change.
;; - Quote normalization: replace curly quotes with straight quotes.
;; - Case and Disambiguation: adjust one expansion to its context.
;; - Core engine: `expand-contractions--expand' ties these together.
;;   Every command ends up calling it on a buffer or a temporary copy.
;; - Public API, Files and directories, Minor mode and key map: the
;;   commands that users call.

;;; Code:

(require 'subr-x)
(require 'seq)

(declare-function dired-get-marked-files "dired")

;;;; Customization

(defgroup expand-contractions nil
  "Expand English contractions in buffers and files."
  :group 'wp
  :prefix "expand-contractions-"
  :link '(url-link "https://github.com/MooersLab/expand-contractions-el"))

(defconst expand-contractions--directory
  (file-name-directory
   (or load-file-name
       (bound-and-true-p byte-compile-current-file)
       buffer-file-name
       default-directory))
  "Directory that holds this package and its CSV data file.")

(defcustom expand-contractions-csv-file
  (expand-file-name "contractions.csv" expand-contractions--directory)
  "CSV file with one contraction and its expansion per line.
The first column is the contraction and the second column is the
expansion.  Blank lines, lines that start with # and a header line
whose first field is \"contraction\" are ignored."
  :type 'file)

(defcustom expand-contractions-user-alist nil
  "Personal contractions as an alist of (CONTRACTION . EXPANSION).
Entries here are added to the CSV table and override CSV entries
with the same contraction."
  :type '(alist :key-type (string :tag "Contraction")
                :value-type (string :tag "Expansion")))

(defcustom expand-contractions-exclude nil
  "Contractions that are never expanded, compared case-insensitively."
  :type '(repeat string))

(defcustom expand-contractions-normalize-quotes t
  "Which curly quotes to replace with straight quotes before expanding.
When t, replace curly single and double quotes.  When `single',
replace only curly single quotes and apostrophes.  When nil, leave
quotes alone.  Contractions written with a curly apostrophe are only
found when single quotes are normalized."
  :type '(choice (const :tag "Single and double quotes" t)
                 (const :tag "Single quotes and apostrophes only" single)
                 (const :tag "Do not change quotes" nil)))

(defcustom expand-contractions-disambiguate t
  "When non-nil, choose between ambiguous expansions from context.
A contraction ending in \\='s that expands to \"is\" becomes \"has\"
when the next word is in `expand-contractions-has-triggers'.  A
contraction ending in \\='d becomes \"had\" when the next word looks
like a past participle and \"would\" otherwise."
  :type 'boolean)

(defcustom expand-contractions-has-triggers
  '("been" "got" "gotten" "had")
  "Words after a \\='s contraction that select \"has\" instead of \"is\"."
  :type '(repeat string))

(defcustom expand-contractions-had-triggers
  '("been" "better" "become" "begun" "beaten" "bitten" "bought" "broken"
    "brought" "built" "caught" "chosen" "done" "drawn" "driven" "drunk"
    "eaten" "fallen" "felt" "flown" "forgiven" "forgotten" "fought"
    "found" "frozen" "given" "gone" "got" "gotten" "grown" "had" "heard"
    "held" "hidden" "kept" "known" "left" "lost" "made" "meant" "met"
    "ridden" "risen" "said" "seen" "sent" "shown" "slept" "sold" "spent"
    "spoken" "stolen" "stood" "sung" "swum" "sworn" "taken" "taught"
    "thought" "thrown" "told" "torn" "understood" "woken" "worn"
    "written")
  "Words after a \\='d contraction that select \"had\" instead of \"would\".
Regular past participles ending in -ed also select \"had\" unless they
are listed in `expand-contractions-ed-base-verbs'."
  :type '(repeat string))

(defcustom expand-contractions-ed-base-verbs
  '("bleed" "breed" "embed" "exceed" "feed" "heed" "need" "proceed"
    "seed" "shed" "shred" "speed" "succeed" "wed")
  "Base verbs that end in -ed and therefore do not signal \"had\"."
  :type '(repeat string))

(defcustom expand-contractions-skippable-words
  '("all" "already" "also" "always" "certainly" "definitely" "ever"
    "just" "nearly" "never" "not" "now" "only" "probably" "really"
    "recently" "still" "surely" "then")
  "Adverbs skipped when looking for the word that resolves ambiguity.
For example, in \"I'd never seen\" the word \"never\" is skipped and
\"seen\" selects \"had\"."
  :type '(repeat string))

(defcustom expand-contractions-title-case t
  "When non-nil, capitalize every word of an expansion in title case.
A capitalized contraction is treated as part of a title when the next
word is capitalized and either the previous word on the line is
capitalized or the line is a heading.  Then \"Things We'll Fix\"
becomes \"Things We Will Fix\" rather than \"Things We will Fix\".
Contractions that begin with \"I'\" never trigger title case."
  :type 'boolean)

(defcustom expand-contractions-title-small-words
  '("a" "an" "and" "as" "at" "but" "by" "for" "in" "nor" "of" "on" "or"
    "the" "to")
  "Words left in lowercase inside a title-case expansion."
  :type '(repeat string))

(defcustom expand-contractions-protect-markup t
  "When non-nil, do not change text in code, comments and markup.
The protected constructs for each kind of file are listed in
`expand-contractions-protected-patterns'."
  :type 'boolean)

(defcustom expand-contractions-protected-patterns
  '((org
     (block "^[ \t]*#\\+begin_\\(src\\|example\\|export\\|comment\\)\\>"
            "^[ \t]*#\\+end_%s\\>")
     (regexp "^[ \t]*#\\+\\(?:latex\\|html\\|attr_[[:alnum:]_]+\\|options\\|property\\|startup\\|setupfile\\|include\\|bibliography\\|cite_export\\|latex_[[:alnum:]_]+\\|html_[[:alnum:]_]+\\)\\(?:\\[[^]\n]*\\]\\)?:.*$")
     (regexp "^[ \t]*#\\(?:[ \t].*\\)?$")
     (regexp "^[ \t]*:\\(?:[ \t].*\\)?$")
     (regexp "^[ \t]*:[[:alnum:]_-]+:.*$")
     (regexp "\\(?:^\\|[[:space:](\"'{]\\)\\(\\([=~]\\)[^[:space:]]\\(?:[^\n]*?[^[:space:]]\\)?\\2\\)" 1)
     (regexp "src_[[:alnum:]-]+\\(?:\\[[^]\n]*\\]\\)?{[^}\n]*}")
     (regexp "\\[\\[\\([^]\n]*\\)\\]" 1))
    (markdown
     (block "^[ \t]*\\(`\\{3,\\}\\|~\\{3,\\}\\)" "^[ \t]*%s")
     (block "<!--" "-->")
     (regexp "``[^\n]+?``")
     (regexp "`[^`\n]+`")
     (regexp "\\](\\([^)\n]*\\))" 1)
     (regexp "<https?://[^>\n]*>"))
    (latex
     (block "\\\\begin{\\(verbatim\\*?\\|Verbatim\\*?\\|lstlisting\\|minted\\|comment\\|alltt\\|filecontents\\*?\\)}"
            "\\\\end{%s}")
     (regexp "\\(?:^\\|[^\\\\]\\)\\(%.*\\)$" 1)
     (regexp "\\\\verb\\*?\\([^[:alpha:]*[:space:]]\\).*?\\1")
     (regexp "\\\\\\(?:lstinline\\|mintinline{[^}\n]*}\\)\\(?:{[^}\n]*}\\|\\([^[:alpha:]{]\\).*?\\1\\)")
     (regexp "\\\\\\(?:url\\|href\\|cite[[:alpha:]]*\\*?\\|[[:alpha:]]*ref\\*?\\|label\\|input\\|include\\|includegraphics\\|bibliography\\|usepackage\\)\\(?:\\[[^]\n]*\\]\\)*{[^}\n]*}"))
    (text))
  "Constructs that are left untouched, grouped by kind of file.
Each element is (KIND RULE...).  KIND is one of the symbols used in
`expand-contractions-file-kinds'.  Each RULE is one of:

  (regexp REGEXP [SUBEXP])  protect the text matched by SUBEXP of
                            REGEXP (default 0, the whole match).
  (block BEGIN END)         protect from a match of BEGIN to the next
                            match of END.  When BEGIN has a first
                            group, a %s in END is replaced by the
                            quoted text of that group.

Searches are case-insensitive."
  :type '(alist :key-type symbol :value-type (repeat sexp)))

(defcustom expand-contractions-file-kinds
  '(("tex" . latex) ("ltx" . latex) ("sty" . latex) ("cls" . latex)
    ("md" . markdown) ("markdown" . markdown) ("qmd" . markdown)
    ("rmd" . markdown)
    ("org" . org)
    ("txt" . text) ("text" . text))
  "Alist mapping file extensions (lowercase) to kinds of file.
Only files with an extension listed here are processed by
`expand-contractions-file' and `expand-contractions-directory'."
  :type '(alist :key-type (string :tag "Extension")
                :value-type (choice (const latex) (const markdown)
                                    (const org) (const text))))

(defcustom expand-contractions-make-backup t
  "When non-nil, back up a file on disk before changing it.
The backup name follows `make-backup-file-name', so it respects
`backup-directory-alist'."
  :type 'boolean)

(defcustom expand-contractions-verbose t
  "When non-nil, report how many contractions were expanded."
  :type 'boolean)

(defvar-local expand-contractions-buffer-kind nil
  "Kind of text in this buffer, overriding detection when non-nil.
One of the symbols `latex', `markdown', `org' or `text'.  Set it as
a file-local variable when the major mode does not reveal the kind.")
(put 'expand-contractions-buffer-kind 'safe-local-variable #'symbolp)

;;;; Small helpers

(defun expand-contractions--plural (count noun)
  "Return COUNT and NOUN as a phrase, adding \"s\" unless COUNT is 1.
For example, 1 and \"file\" give \"1 file\", and 3 gives \"3 files\"."
  (format "%d %s%s" count noun (if (= count 1) "" "s")))

(defun expand-contractions--capitalize-first (string)
  "Return STRING with its first character in uppercase.
Unlike `capitalize', the rest of STRING is left alone."
  (concat (upcase (substring string 0 1)) (substring string 1)))

;;;; Contraction table

(defconst expand-contractions--curly-single-quotes "[‘’‛ʼ]"
  "Regexp that matches one curly single quote or apostrophe.")

(defconst expand-contractions--curly-double-quotes "[“”„‟]"
  "Regexp that matches one curly double quote.")

(defconst expand-contractions--before-contraction
  "\\(?:^\\|[^[:alnum:]_]\\)"
  "Regexp for the text allowed just before a contraction.
A contraction starts at the beginning of a line or after a character
that cannot be part of a word.")

(defconst expand-contractions--after-contraction
  (concat "\\(?:\\'"                              ; the end of the text
          "\\|[^[:alnum:]_']"                     ; a non-word character
          "\\|'\\(?:\\'\\|[^[:alnum:]_]\\)\\)")   ; a closing single quote
  "Regexp for the text allowed just after a contraction.
An apostrophe may follow only when it closes a quotation, which stops
a short entry from matching the front of a longer contraction.")

(defvar expand-contractions--table nil
  "Hash table mapping lowercase contractions to expansions.")

(defvar expand-contractions--regexp nil
  "Regexp that matches any contraction.  Group 1 is the contraction.")

(defvar expand-contractions--signature nil
  "Inputs used to build the current table, to detect changes.")

(defun expand-contractions--unquote (field)
  "Trim FIELD and remove CSV double quotes around it."
  (let ((trimmed (string-trim field)))
    (if (and (>= (length trimmed) 2)
             (string-prefix-p "\"" trimmed)
             (string-suffix-p "\"" trimmed))
        (replace-regexp-in-string "\"\"" "\"" (substring trimmed 1 -1) t t)
      trimmed)))

(defun expand-contractions--straighten (string)
  "Return STRING with curly single quotes replaced by apostrophes."
  (replace-regexp-in-string expand-contractions--curly-single-quotes "'"
                            string t t))

(defun expand-contractions--table-key (contraction)
  "Return the key under which CONTRACTION is stored in the table."
  (downcase (expand-contractions--straighten contraction)))

(defun expand-contractions--parse-csv-line (line)
  "Return (CONTRACTION . EXPANSION) for LINE of a CSV file, or nil.
The result is nil for a blank line, a comment line that starts with #,
the header line, and a line without two non-empty fields."
  (let ((line (string-trim line)))
    (when (and (not (string-prefix-p "#" line))
               (string-match "\\`\\([^,]+\\),\\(.+\\)\\'" line))
      (let ((contraction (expand-contractions--straighten
                          (expand-contractions--unquote (match-string 1 line))))
            (expansion (expand-contractions--unquote (match-string 2 line))))
        (unless (or (string-empty-p contraction)
                    (string-empty-p expansion)
                    (string= (downcase contraction) "contraction"))
          (cons contraction expansion))))))

(defun expand-contractions-read-csv (file)
  "Read FILE and return an alist of (CONTRACTION . EXPANSION).
Only the first comma on each line separates the two fields."
  (with-temp-buffer
    (insert-file-contents file)
    (delq nil (mapcar #'expand-contractions--parse-csv-line
                      (split-string (buffer-string) "\n")))))

(defun expand-contractions--make-table ()
  "Return a hash table built from the CSV file and the user settings.
Entries in `expand-contractions-user-alist' override the CSV file,
and entries in `expand-contractions-exclude' are left out."
  (unless (file-readable-p expand-contractions-csv-file)
    (user-error "Cannot read contractions file %s"
                expand-contractions-csv-file))
  (let ((table (make-hash-table :test #'equal))
        (excluded (mapcar #'expand-contractions--table-key
                          expand-contractions-exclude)))
    (dolist (entry (append (expand-contractions-read-csv
                            expand-contractions-csv-file)
                           expand-contractions-user-alist))
      (let ((key (expand-contractions--table-key (car entry))))
        (unless (member key excluded)
          (puthash key (cdr entry) table))))
    table))

(defun expand-contractions--make-regexp (contractions)
  "Return a regexp that matches any of CONTRACTIONS as a whole word.
Group 1 is the contraction.  Return nil when CONTRACTIONS is empty."
  (and contractions
       (concat expand-contractions--before-contraction
               "\\(" (regexp-opt contractions) "\\)"
               expand-contractions--after-contraction)))

(defun expand-contractions--build ()
  "Build the hash table and regexp from the CSV file and user settings."
  (let ((table (expand-contractions--make-table)))
    (setq expand-contractions--table table
          expand-contractions--regexp
          (expand-contractions--make-regexp (hash-table-keys table)))))

(defun expand-contractions--ensure-table ()
  "Build the contraction table if it is missing or out of date."
  (let ((signature (list expand-contractions-csv-file
                         (file-attribute-modification-time
                          (file-attributes expand-contractions-csv-file))
                         expand-contractions-user-alist
                         expand-contractions-exclude)))
    (unless (and expand-contractions--table
                 (equal signature expand-contractions--signature))
      (expand-contractions--build)
      (setq expand-contractions--signature signature))))

;;;###autoload
(defun expand-contractions-reload ()
  "Reload the contraction table from `expand-contractions-csv-file'."
  (interactive)
  (setq expand-contractions--signature nil)
  (expand-contractions--ensure-table)
  (when (called-interactively-p 'interactive)
    (message "Loaded %d contractions"
             (hash-table-count expand-contractions--table))))

(defun expand-contractions-lookup (contraction)
  "Return the expansion of CONTRACTION, or nil when it is unknown.
The lookup ignores case and curly apostrophes.  Context-based
disambiguation is not applied."
  (expand-contractions--ensure-table)
  (gethash (expand-contractions--table-key contraction)
           expand-contractions--table))

(defun expand-contractions-alist ()
  "Return the active contraction table as a sorted alist."
  (expand-contractions--ensure-table)
  (let (entries)
    (maphash (lambda (contraction expansion)
               (push (cons contraction expansion) entries))
             expand-contractions--table)
    (sort entries (lambda (a b) (string< (car a) (car b))))))

;;;; Kinds of file

(defun expand-contractions--file-kind (file)
  "Return the kind of FILE from its extension, or nil if unsupported."
  (let ((extension (file-name-extension file)))
    (and extension
         (cdr (assoc (downcase extension) expand-contractions-file-kinds)))))

(defun expand-contractions--buffer-kind ()
  "Return the kind of text in the current buffer."
  (or expand-contractions-buffer-kind
      (cond ((derived-mode-p 'org-mode) 'org)
            ((derived-mode-p 'markdown-mode 'gfm-mode 'quarto-mode
                             'poly-markdown-mode 'poly-quarto-mode)
             'markdown)
            ((derived-mode-p 'tex-mode 'latex-mode 'LaTeX-mode 'TeX-mode
                             'TeX-latex-mode 'plain-tex-mode)
             'latex))
      (and buffer-file-name (expand-contractions--file-kind buffer-file-name))
      'text))

;;;; Protected regions

;; A protected range is a cons (START . END).  The functions below
;; first collect ranges as buffer positions, one rule at a time, then
;; merge the overlaps and convert the result to markers.  Markers are
;; needed because every expansion changes the length of the text, and
;; the ranges must keep pointing at the same code or markup.

(defun expand-contractions--regexp-rule-ranges (regexp subexp)
  "Return ranges covering group SUBEXP of every match of REGEXP."
  (let (ranges)
    (goto-char (point-min))
    (while (and (not (eobp)) (re-search-forward regexp nil t))
      (when (match-beginning subexp)
        (push (cons (match-beginning subexp) (match-end subexp)) ranges))
      ;; An empty match leaves point in place, so step over it.
      (when (= (match-beginning 0) (match-end 0))
        (forward-char 1)))
    ranges))

(defun expand-contractions--block-end-regexp (end)
  "Return the regexp that closes the block whose opening just matched.
END is the END part of a block rule.  A %s in END stands for the text
of group 1 of the opening match, such as the name of an environment."
  (if (and (match-beginning 1) (string-match-p "%s" end))
      (format end (regexp-quote (match-string 1)))
    end))

(defun expand-contractions--block-rule-ranges (begin end)
  "Return ranges that run from each match of BEGIN to the next match of END.
A block that is never closed runs to the end of the accessible text."
  (let (ranges)
    (goto-char (point-min))
    (while (re-search-forward begin nil t)
      (let ((start (match-beginning 0))
            (end-regexp (expand-contractions--block-end-regexp end)))
        (unless (re-search-forward end-regexp nil t)
          (goto-char (point-max)))
        (push (cons start (point)) ranges)))
    ranges))

(defun expand-contractions--rule-ranges (rule)
  "Return the ranges protected by RULE in the accessible buffer.
RULE has one of the forms described in
`expand-contractions-protected-patterns'."
  (pcase rule
    (`(regexp ,regexp . ,rest)
     (expand-contractions--regexp-rule-ranges regexp (or (car rest) 0)))
    (`(block ,begin ,end)
     (expand-contractions--block-rule-ranges begin end))))

(defun expand-contractions--merge-ranges (ranges)
  "Return RANGES sorted by start, with overlapping ranges joined."
  (let (merged)
    (dolist (range (sort ranges (lambda (a b) (< (car a) (car b)))))
      (let ((previous (car merged)))
        (if (and previous (<= (car range) (cdr previous)))
            (setcdr previous (max (cdr range) (cdr previous)))
          (push (cons (car range) (cdr range)) merged))))
    (nreverse merged)))

(defun expand-contractions--protected-ranges (kind)
  "Return sorted (START . END) marker pairs of protected text for KIND.
Positions refer to the accessible part of the current buffer."
  (let ((case-fold-search t)
        ranges)
    (when expand-contractions-protect-markup
      (save-excursion
        (dolist (rule (cdr (assq kind expand-contractions-protected-patterns)))
          (setq ranges (nconc (expand-contractions--rule-ranges rule)
                              ranges)))))
    (mapcar (lambda (range)
              (cons (copy-marker (car range)) (copy-marker (cdr range))))
            (expand-contractions--merge-ranges ranges))))

(defun expand-contractions--release (ranges)
  "Detach the markers in RANGES."
  (dolist (range ranges)
    (set-marker (car range) nil)
    (set-marker (cdr range) nil)))

(defmacro expand-contractions--with-protected-ranges (spec &rest body)
  "Run BODY with the protected ranges of the buffer bound to a variable.
SPEC is (VAR KIND).  VAR is bound to the protected ranges for KIND, the
kind of text.  The markers in the ranges are detached afterwards, even
after an error, so that they do not slow down later edits of the buffer.

\(fn (VAR KIND) BODY...)"
  (declare (indent 1) (debug ((symbolp form) body)))
  (let ((var (car spec))
        (kind (cadr spec)))
    `(let ((,var (expand-contractions--protected-ranges ,kind)))
       (unwind-protect
           (progn ,@body)
         (expand-contractions--release ,var)))))

;; A search moves forward through the buffer, so it never needs to look
;; at a range that ends before the current match.  The two functions
;; below let a search drop those ranges as it goes and then test only
;; the first range that is left.

(defun expand-contractions--ranges-ending-after (ranges pos)
  "Return the tail of sorted RANGES without the ranges that end by POS."
  (while (and ranges (<= (cdar ranges) pos))
    (setq ranges (cdr ranges)))
  ranges)

(defun expand-contractions--range-covers-p (range pos)
  "Return non-nil when the start of RANGE is at or before POS.
RANGE may be nil.  Call this on the first element of the result of
`expand-contractions--ranges-ending-after', which is already known to
end after POS."
  (and range (<= (car range) pos)))

;;;; Quote normalization

(defun expand-contractions--quote-replacements ()
  "Return an alist of (REGEXP . STRAIGHT-QUOTE) for the quotes to replace.
The choice follows `expand-contractions-normalize-quotes'."
  (let ((single (cons expand-contractions--curly-single-quotes "'"))
        (double (cons expand-contractions--curly-double-quotes "\"")))
    (pcase expand-contractions-normalize-quotes
      ('nil nil)
      ('single (list single))
      (_ (list single double)))))

(defun expand-contractions--normalize-quotes (ranges)
  "Replace curly quotes outside RANGES in the accessible buffer.
Which quotes are replaced depends on
`expand-contractions-normalize-quotes'.  Return the number replaced."
  (let ((count 0))
    (save-excursion
      (pcase-dolist (`(,curly . ,straight)
                     (expand-contractions--quote-replacements))
        (goto-char (point-min))
        (let ((remaining ranges))
          (while (re-search-forward curly nil t)
            (let ((pos (match-beginning 0)))
              (setq remaining
                    (expand-contractions--ranges-ending-after remaining pos))
              (unless (expand-contractions--range-covers-p (car remaining) pos)
                (replace-match straight t t)
                (setq count (1+ count))))))))
    count))

;;;; Case

(defconst expand-contractions--heading-regexp
  (concat "^[ \t]*\\(?:\\*+[ \t]\\|#+[ \t]\\|#\\+\\(?:sub\\)?title:"
          "\\|.*\\\\\\(?:part\\|chapter\\|\\(?:sub\\)*section\\|paragraph"
          "\\|title\\|caption\\)\\*?\\(?:\\[[^]\n]*\\]\\)?{\\)")
  "Regexp that matches the start of a heading or title line.")

(defun expand-contractions--capitalized-word-follows-p (pos)
  "Return non-nil when a capitalized word follows POS on the same line."
  (save-excursion
    (goto-char pos)
    (let ((case-fold-search nil))
      (looking-at "[ \t]+[[:upper:]]"))))

(defun expand-contractions--capitalized-word-precedes-p (pos)
  "Return non-nil when a capitalized word precedes POS on the same line."
  (save-excursion
    (goto-char pos)
    (let ((case-fold-search nil))
      (looking-back
       "\\(?:^\\|[^[:alpha:]'-]\\)[[:upper:]][[:alpha:]'-]*[ \t]+"
       (line-beginning-position)))))

(defun expand-contractions--on-heading-line-p (pos)
  "Return non-nil when POS is on a heading or title line."
  (save-excursion
    (goto-char pos)
    (goto-char (line-beginning-position))
    (let ((case-fold-search t))
      (looking-at expand-contractions--heading-regexp))))

(defun expand-contractions--title-context-p (original beg end)
  "Return non-nil when ORIGINAL between BEG and END is in a title.
The next word must be capitalized.  In addition, either the previous
word is capitalized or the line is a heading."
  (and expand-contractions-title-case
       (not (string-prefix-p "i'" (downcase original)))
       (save-match-data
         (and (expand-contractions--capitalized-word-follows-p end)
              (or (expand-contractions--capitalized-word-precedes-p beg)
                  (expand-contractions--on-heading-line-p beg))))))

(defun expand-contractions--title-case (expansion)
  "Return EXPANSION with each word capitalized, except small words.
The first word is always capitalized."
  (mapconcat
   #'identity
   (seq-map-indexed
    (lambda (word index)
      (if (and (> index 0)
               (member (downcase word) expand-contractions-title-small-words))
          word
        (expand-contractions--capitalize-first word)))
    (split-string expansion " +" t))
   " "))

(defun expand-contractions--all-caps-p (letters)
  "Return non-nil when LETTERS has two or more letters, all uppercase."
  (and (> (length letters) 1)
       (string= letters (upcase letters))
       (not (string= letters (downcase letters)))))

(defun expand-contractions--capitalized-p (letters)
  "Return non-nil when the first character of LETTERS is uppercase."
  (let ((first (aref letters 0)))
    (/= first (downcase first))))

(defun expand-contractions--apply-case (original expansion &optional title)
  "Return EXPANSION with the capitalization pattern of ORIGINAL.
When TITLE is non-nil and ORIGINAL is capitalized, use title case."
  (let ((letters (replace-regexp-in-string "[^[:alpha:]]" "" original)))
    (cond
     ((string-empty-p letters) expansion)
     ((expand-contractions--all-caps-p letters) (upcase expansion))
     ((not (expand-contractions--capitalized-p letters)) expansion)
     (title (expand-contractions--title-case expansion))
     (t (expand-contractions--capitalize-first expansion)))))

;;;; Disambiguation

(defconst expand-contractions--max-words-scanned 3
  "How many words after a contraction are examined to resolve ambiguity.
Words in `expand-contractions-skippable-words' use up this allowance.")

(defun expand-contractions--next-word (pos)
  "Return the first non-skippable word after POS in lowercase, or nil.
Give up after `expand-contractions--max-words-scanned' words."
  (save-excursion
    (save-match-data
      (goto-char pos)
      (let ((words-left expand-contractions--max-words-scanned)
            found)
        (while (and (not found)
                    (> words-left 0)
                    (looking-at "[ \t\n]+\\([[:alpha:]]+\\)"))
          (let ((word (downcase (match-string-no-properties 1))))
            (goto-char (match-end 0))
            (setq words-left (1- words-left))
            (unless (member word expand-contractions-skippable-words)
              (setq found word))))
        found))))

(defun expand-contractions--has-word-p (word)
  "Return non-nil if \"has\" is the right reading of \\='s before WORD."
  (member word expand-contractions-has-triggers))

(defun expand-contractions--had-word-p (word)
  "Return non-nil if \"had\" is the right reading of \\='d before WORD."
  (or (member word expand-contractions-had-triggers)
      (and (> (length word) 3)
           (string-suffix-p "ed" word)
           (not (member word expand-contractions-ed-base-verbs)))))

(defun expand-contractions--disambiguate (contraction expansion pos)
  "Return the best expansion of CONTRACTION given the text after POS.
EXPANSION is the table entry.  A table entry that ends in \"is\" may
become \"has\", and one that ends in \"would\" or \"had\" may become
\"had\", depending on the next word."
  (if (not expand-contractions-disambiguate)
      expansion
    (let ((key (downcase contraction))
          (case-fold-search nil))
      (cond
       ((and (string-suffix-p "'s" key)
             (string-match "\\`\\(.+\\) is\\'" expansion))
        (let ((subject (match-string 1 expansion))
              (word (expand-contractions--next-word pos)))
          (if (and word (expand-contractions--has-word-p word))
              (concat subject " has")
            expansion)))
       ((and (string-suffix-p "'d" key)
             (string-match "\\`\\(.+\\) \\(?:would\\|had\\)\\'" expansion))
        (let ((subject (match-string 1 expansion))
              (word (expand-contractions--next-word pos)))
          (if (and word (expand-contractions--had-word-p word))
              (concat subject " had")
            expansion)))
       (t expansion)))))

;;;; Core engine

(defun expand-contractions--replacement (original beg end)
  "Return the replacement for the contraction ORIGINAL at BEG to END.
The table entry is adjusted for the next word and for the
capitalization of ORIGINAL."
  (let ((entry (gethash (downcase original) expand-contractions--table)))
    (expand-contractions--apply-case
     original
     (expand-contractions--disambiguate original entry end)
     (expand-contractions--title-context-p original beg end))))

(defun expand-contractions--ask (beg end original expansion)
  "Ask whether to replace ORIGINAL between BEG and END with EXPANSION.
Return one of the characters y, n, ! or q."
  (let ((overlay (make-overlay beg end)))
    (overlay-put overlay 'face 'query-replace)
    (unwind-protect
        (save-match-data
          (goto-char end)
          (read-char-choice
           (format "Expand \"%s\" to \"%s\"? (y, n, ! for all, q to quit) "
                   original expansion)
           '(?y ?n ?! ?q)))
      (delete-overlay overlay))))

(defun expand-contractions--expand-outside (ranges query)
  "Expand the contractions that are outside RANGES.
RANGES is the sorted list of protected ranges.  When QUERY is non-nil,
ask before each replacement.  Return the number of replacements."
  (let ((count 0)
        (remaining ranges)
        quit)
    (goto-char (point-min))
    (while (and (not quit)
                (re-search-forward expand-contractions--regexp nil t))
      (let ((beg (match-beginning 1))
            (end (match-end 1)))
        (setq remaining
              (expand-contractions--ranges-ending-after remaining beg))
        (if (expand-contractions--range-covers-p (car remaining) beg)
            ;; The match is protected.  Resume after the protected text.
            (goto-char (max end (cdar remaining)))
          (let* ((original (match-string-no-properties 1))
                 (replacement
                  (expand-contractions--replacement original beg end))
                 (answer (if query
                             (expand-contractions--ask
                              beg end original replacement)
                           ?y)))
            (pcase answer
              (?q (setq quit t))
              (?n (goto-char end))
              (_
               ;; The answer is y, or ! to stop asking.
               (when (eq answer ?!)
                 (setq query nil))
               (goto-char beg)
               (delete-region beg end)
               (insert replacement)
               (setq count (1+ count))))))))
    count))

(defun expand-contractions--expand (kind &optional query)
  "Expand contractions in the accessible part of the buffer.
KIND selects the protected constructs.  When QUERY is non-nil, ask
before each replacement.  Return the number of replacements."
  (expand-contractions--ensure-table)
  (let ((case-fold-search t))
    (expand-contractions--with-protected-ranges (ranges kind)
      (save-excursion
        (expand-contractions--normalize-quotes ranges)
        (if expand-contractions--regexp
            (expand-contractions--expand-outside ranges query)
          0)))))

(defmacro expand-contractions--with-undo-group (&rest body)
  "Run BODY and amalgamate its edits into a single undo step."
  (declare (indent 0) (debug t))
  (let ((handle (make-symbol "handle")))
    `(if (eq buffer-undo-list t)
         (progn ,@body)
       (let ((,handle (prepare-change-group)))
         (unwind-protect
             (progn (activate-change-group ,handle) ,@body)
           (undo-amalgamate-change-group ,handle)
           (accept-change-group ,handle))))))

(defun expand-contractions--report (count &optional where)
  "Report COUNT replacements, optionally naming WHERE."
  (when expand-contractions-verbose
    (message "Expanded %s%s"
             (expand-contractions--plural count "contraction")
             (if where (format " in %s" where) ""))))

;;;; Public API

(defun expand-contractions-string (string &optional kind)
  "Return STRING with its contractions expanded.
KIND is the kind of text (`latex', `markdown', `org' or `text') and
defaults to `text'."
  (with-temp-buffer
    (insert string)
    (expand-contractions--expand (or kind 'text))
    (buffer-string)))

;;;###autoload
(defun expand-contractions-region (beg end &optional query)
  "Expand all contractions between BEG and END.
With QUERY non-nil (interactively, a prefix argument), ask before
each replacement.  Return the number of replacements."
  (interactive "r\nP")
  (barf-if-buffer-read-only)
  (let ((kind (expand-contractions--buffer-kind))
        count)
    (expand-contractions--with-undo-group
      (save-restriction
        (narrow-to-region beg end)
        (setq count (expand-contractions--expand kind query))))
    (expand-contractions--report count)
    count))

;;;###autoload
(defun expand-contractions-buffer (&optional query)
  "Expand all contractions in the accessible part of the current buffer.
With QUERY non-nil (interactively, a prefix argument), ask before
each replacement.  Return the number of replacements."
  (interactive "P")
  (expand-contractions-region (point-min) (point-max) query))

;;;###autoload
(defun expand-contractions-dwim (&optional query)
  "Expand contractions in the active region, or else the whole buffer.
With QUERY non-nil (interactively, a prefix argument), ask before
each replacement."
  (interactive "P")
  (if (use-region-p)
      (expand-contractions-region (region-beginning) (region-end) query)
    (expand-contractions-buffer query)))

;;;###autoload
(defun expand-contractions-query-buffer ()
  "Expand contractions in the buffer, asking before each one."
  (interactive)
  (expand-contractions-buffer t))

(defun expand-contractions--bounds-at-point ()
  "Return (BEG . END) of the contraction at or just before point, or nil.
Only the current line is searched."
  (let ((origin (point))
        (case-fold-search t)
        bounds)
    (save-excursion
      (goto-char (line-beginning-position))
      (while (and (not bounds)
                  (re-search-forward expand-contractions--regexp
                                     (line-end-position) t))
        (if (<= (match-beginning 1) origin (match-end 1))
            (setq bounds (cons (match-beginning 1) (match-end 1)))
          (goto-char (match-end 1)))))
    bounds))

;;;###autoload
(defun expand-contractions-at-point ()
  "Expand the contraction at or just before point.
The surrounding text is taken into account, as in the buffer and
region commands, so \"he\\='s been\" becomes \"he has been\" and a
contraction in a title is expanded in title case.  Protected markup
is ignored because you chose this contraction yourself.  Return 1,
the number of replacements."
  (interactive)
  (barf-if-buffer-read-only)
  (expand-contractions--ensure-table)
  (let ((bounds (expand-contractions--bounds-at-point)))
    (unless bounds
      (user-error "No contraction at point"))
    (pcase-let* ((`(,beg . ,end) bounds)
                 (original (buffer-substring-no-properties beg end))
                 ;; Compute the replacement before changing the text,
                 ;; while the words around the contraction are in place.
                 (replacement
                  (expand-contractions--replacement original beg end)))
      (save-excursion
        (goto-char beg)
        (delete-region beg end)
        (insert replacement))
      1)))

;;;###autoload
(defun expand-contractions-count (&optional beg end)
  "Report the number of contractions in the buffer or region.
BEG and END default to the region when active, otherwise the
accessible buffer.  Nothing is changed.  Return the count."
  (interactive)
  (let* ((beg (or beg (if (use-region-p) (region-beginning) (point-min))))
         (end (or end (if (use-region-p) (region-end) (point-max))))
         (kind (expand-contractions--buffer-kind))
         (text (buffer-substring-no-properties beg end))
         ;; Expand a copy of the text so that the buffer is untouched.
         (count (with-temp-buffer
                  (insert text)
                  (expand-contractions--expand kind))))
    (when (called-interactively-p 'interactive)
      (message "%s found" (expand-contractions--plural count "contraction")))
    count))

;;;###autoload
(defun expand-contractions-occur ()
  "List every contraction in the buffer in an Occur buffer.
Protected markup is not excluded from this listing."
  (interactive)
  (expand-contractions--ensure-table)
  (let ((case-fold-search t)
        (search-upper-case nil))
    (occur expand-contractions--regexp 1)))

;;;###autoload
(defun expand-contractions-normalize-quotes-region (beg end)
  "Replace curly quotes with straight quotes between BEG and END.
This ignores `expand-contractions-normalize-quotes' and replaces both
single and double curly quotes outside protected markup."
  (interactive "r")
  (barf-if-buffer-read-only)
  (let ((kind (expand-contractions--buffer-kind))
        (expand-contractions-normalize-quotes t)
        count)
    (save-restriction
      (narrow-to-region beg end)
      (expand-contractions--with-protected-ranges (ranges kind)
        (setq count (expand-contractions--normalize-quotes ranges))))
    (when expand-contractions-verbose
      (message "Replaced %s" (expand-contractions--plural count "curly quote")))
    count))

;;;###autoload
(defun expand-contractions-normalize-quotes-buffer ()
  "Replace curly quotes with straight quotes in the buffer."
  (interactive)
  (expand-contractions-normalize-quotes-region (point-min) (point-max)))

;;;###autoload
(defun expand-contractions-add (contraction expansion &optional save)
  "Add CONTRACTION with EXPANSION to `expand-contractions-user-alist'.
When SAVE is non-nil (interactively, after confirmation), save the
variable with Customize so the entry persists between sessions."
  (interactive
   (let* ((contraction (read-string "Contraction: "))
          (expansion (read-string
                      (format "Expansion of \"%s\": " contraction))))
     (list contraction expansion (y-or-n-p "Save for future sessions? "))))
  (setq contraction (expand-contractions--straighten (string-trim contraction))
        expansion (string-trim expansion))
  (when (or (string-empty-p contraction) (string-empty-p expansion))
    (user-error "Both the contraction and the expansion are required"))
  (let ((alist (cons (cons contraction expansion)
                     (assoc-delete-all contraction
                                       (copy-sequence
                                        expand-contractions-user-alist)))))
    (if save
        (customize-save-variable 'expand-contractions-user-alist alist)
      (setq expand-contractions-user-alist alist)))
  (expand-contractions-reload)
  (message "\"%s\" now expands to \"%s\"" contraction expansion))

;;;###autoload
(defun expand-contractions-list ()
  "Show the active contraction table in a help buffer."
  (interactive)
  (let ((alist (expand-contractions-alist)))
    (with-help-window "*Contractions*"
      (princ (format "%d contractions from %s\n\n"
                     (length alist) expand-contractions-csv-file))
      (pcase-dolist (`(,contraction . ,expansion) alist)
        (princ (format "%-20s %s\n" contraction expansion))))))

;;;; Files and directories

(defun expand-contractions--check-file (file kind visiting-buffer)
  "Signal a `user-error' unless FILE can be rewritten safely.
KIND is the kind of FILE, or nil when its extension is unsupported.
VISITING-BUFFER is the buffer that visits FILE, or nil."
  (unless kind
    (user-error "Unsupported file type: %s" file))
  (unless (file-writable-p file)
    (user-error "File is not writable: %s" file))
  (when (and visiting-buffer (buffer-modified-p visiting-buffer))
    (user-error "Buffer visiting %s has unsaved changes.  Save it first"
                (file-name-nondirectory file))))

(defun expand-contractions--rewrite-file (file kind)
  "Expand contractions in FILE of KIND and write it back if it changed.
A backup is made first when `expand-contractions-make-backup' is
non-nil.  The coding system of FILE is kept.  Return (COUNT . CHANGED),
where CHANGED is non-nil when FILE was written.  CHANGED can be non-nil
with a COUNT of zero when only curly quotes were replaced."
  (with-temp-buffer
    (insert-file-contents file)
    (set-buffer-modified-p nil)
    (let* ((coding last-coding-system-used)
           (count (expand-contractions--expand kind))
           (changed (buffer-modified-p)))
      (when changed
        (when expand-contractions-make-backup
          (copy-file file (make-backup-file-name file) t t))
        (let ((coding-system-for-write coding))
          (write-region nil nil file nil 'silent)))
      (cons count changed))))

(defun expand-contractions--process-file (file)
  "Expand contractions in FILE on disk and return the count.
The file is written only when its text is modified.  A buffer
visiting FILE is reverted afterwards."
  (let* ((file (expand-file-name file))
         (kind (expand-contractions--file-kind file))
         (visiting-buffer (find-buffer-visiting file)))
    (expand-contractions--check-file file kind visiting-buffer)
    (pcase-let ((`(,count . ,changed)
                 (expand-contractions--rewrite-file file kind)))
      (when (and changed visiting-buffer)
        (with-current-buffer visiting-buffer
          (revert-buffer t t t)))
      count)))

(defun expand-contractions--process-files (files)
  "Expand contractions in each of FILES on disk.
Return an alist of (FILE . COUNT) in the order of FILES."
  (mapcar (lambda (file)
            (cons file (expand-contractions--process-file file)))
          files))

(defun expand-contractions--total (results)
  "Return the sum of the counts in RESULTS, an alist of (FILE . COUNT)."
  (apply #'+ (mapcar #'cdr results)))

(defun expand-contractions--supported-file-p (file)
  "Return non-nil when FILE is a directory or has a supported extension."
  (or (file-directory-p file)
      (expand-contractions--file-kind file)))

;;;###autoload
(defun expand-contractions-file (file)
  "Expand all contractions in FILE without visiting it.
FILE may be a LaTeX (.tex), Markdown (.md), Quarto (.qmd), Org (.org)
or plain text (.txt) file; see `expand-contractions-file-kinds'.  A
backup is made first when `expand-contractions-make-backup' is
non-nil.  Return the number of replacements."
  (interactive
   (list (read-file-name "Expand contractions in file: " nil nil t nil
                         #'expand-contractions--supported-file-p)))
  (let ((count (expand-contractions--process-file file)))
    (expand-contractions--report count (file-name-nondirectory file))
    count))

(defun expand-contractions--hidden-p (file)
  "Return non-nil when the last component of FILE begins with a dot."
  (string-prefix-p "." (file-name-nondirectory file)))

(defun expand-contractions--directory-files (dir recursive)
  "Return supported files in DIR, descending into subdirectories if RECURSIVE.
Hidden files and hidden directories such as .git are skipped."
  (let ((supported-extension
         (concat "\\."
                 (regexp-opt (mapcar #'car expand-contractions-file-kinds))
                 "\\'")))
    (seq-filter
     (lambda (file)
       (and (file-regular-p file)
            (not (expand-contractions--hidden-p file))
            (expand-contractions--file-kind file)))
     (if recursive
         (directory-files-recursively
          dir supported-extension nil
          (lambda (subdir) (not (expand-contractions--hidden-p subdir))))
       (directory-files dir t supported-extension)))))

;;;###autoload
(defun expand-contractions-directory (dir &optional recursive)
  "Expand contractions in every supported file in DIR.
With RECURSIVE non-nil (interactively, a prefix argument), include
subdirectories.  Return an alist of (FILE . COUNT) for changed files."
  (interactive
   (list (read-directory-name "Expand contractions in directory: " nil nil t)
         current-prefix-arg))
  (let ((files (expand-contractions--directory-files
                (expand-file-name dir) recursive)))
    (when (and (called-interactively-p 'interactive)
               (not (yes-or-no-p
                     (format "Expand contractions in %s? "
                             (expand-contractions--plural
                              (length files) "file")))))
      (user-error "Cancelled"))
    (let ((results (seq-filter (lambda (result) (> (cdr result) 0))
                               (expand-contractions--process-files files))))
      (when expand-contractions-verbose
        (message "Expanded %s in %d of %s"
                 (expand-contractions--plural
                  (expand-contractions--total results) "contraction")
                 (length results)
                 (expand-contractions--plural (length files) "file")))
      results)))

;;;###autoload
(defun expand-contractions-dired-marked-files ()
  "Expand contractions in the files marked in Dired."
  (interactive)
  (require 'dired)
  (let ((files (seq-filter #'expand-contractions--file-kind
                           (dired-get-marked-files))))
    (unless files
      (user-error "No supported files are marked"))
    (let ((total (expand-contractions--total
                  (expand-contractions--process-files files))))
      (when expand-contractions-verbose
        (message "Expanded %s in %s"
                 (expand-contractions--plural total "contraction")
                 (expand-contractions--plural (length files) "file")))
      (when (derived-mode-p 'dired-mode)
        (revert-buffer))
      total)))

;;;###autoload
(defun expand-contractions-batch ()
  "Expand contractions in the files named on the command line.
Run Emacs in batch mode with the options --batch, -l
expand-contractions.el and -f expand-contractions-batch, followed by
the names of the files.  The exit status is 1 if any file failed."
  (unless noninteractive
    (user-error "`expand-contractions-batch' is for use with --batch"))
  (let ((status 0))
    (while command-line-args-left
      (let ((file (pop command-line-args-left)))
        (condition-case err
            (princ (format "%s: %d\n" file
                           (expand-contractions--process-file file)))
          (error
           (setq status 1)
           (princ (format "%s: %s\n" file (error-message-string err)))))))
    (kill-emacs status)))

;;;; Minor mode and key map

(defun expand-contractions--before-save ()
  "Expand contractions in the buffer silently before saving."
  (let ((expand-contractions-verbose nil))
    (expand-contractions-buffer)))

;;;###autoload
(define-minor-mode expand-contractions-mode
  "Expand contractions automatically each time the buffer is saved."
  :lighter " Exp"
  (if expand-contractions-mode
      (add-hook 'before-save-hook #'expand-contractions--before-save nil t)
    (remove-hook 'before-save-hook #'expand-contractions--before-save t)))

;;;###autoload
(defvar expand-contractions-command-map
  (let ((map (make-sparse-keymap)))
    (define-key map "b" #'expand-contractions-buffer)
    (define-key map "r" #'expand-contractions-region)
    (define-key map "e" #'expand-contractions-dwim)
    (define-key map "p" #'expand-contractions-at-point)
    (define-key map "q" #'expand-contractions-query-buffer)
    (define-key map "f" #'expand-contractions-file)
    (define-key map "d" #'expand-contractions-directory)
    (define-key map "c" #'expand-contractions-count)
    (define-key map "o" #'expand-contractions-occur)
    (define-key map "l" #'expand-contractions-list)
    (define-key map "a" #'expand-contractions-add)
    (define-key map "\"" #'expand-contractions-normalize-quotes-buffer)
    (define-key map "m" #'expand-contractions-mode)
    map)
  "Key map for `expand-contractions' commands.
Bind it to a prefix key, for example:

  (global-set-key (kbd \"C-c e\") expand-contractions-command-map)")
;;;###autoload
(fset 'expand-contractions-command-map expand-contractions-command-map)

(provide 'expand-contractions)
;;; expand-contractions.el ends here
