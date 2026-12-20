# Jay Curayag – Portfolio

Live site: https://jayxzqiox.github.io/FINALPORTFOLIO/

## Folder structure

```
FINALPORTFOLIO/
├── index.html            page content
├── css/
│   └── style.css         all styles and animations
├── js/
│   └── main.js           loader, particles, scroll effects, filters
├── images/
│   ├── favicon.svg       browser tab icon
│   ├── profile/          profile.png
│   └── projects/         project screenshots and photos
├── code/
│   ├── smart-refill.asm  shown by the "View code" button
│   └── smart-refill.s    (second tab in the same viewer)
└── files/
    └── Jay-Curayag-CV.pdf
```

## Images

All project images are in `images/projects/`:
pos-system, whack-me, woundscan, sumobra, pcb-design,
pos-cpp, foodshare, roots-branches (all .jpg).

Pickle Rush, Driver Drowsiness Detection, ImpactID and Smart Refill use animated
illustrations built into index.html, so they need no image.
To swap any image, replace the file and keep the same name.

## Editing projects

Projects live in the `#projects` section of `index.html`.
Featured projects are `<article class="project">` blocks.
Smaller projects are `<article class="card">` blocks; the `data-cat`
attribute (`hardware`, `software`) controls the filter buttons.

## Showing code

Any button with `data-code="path/to/file"` opens the code viewer
(line numbers, copy and download). Put the file in `code/` and add:

```html
<button type="button" class="btn btn--solid mag" data-code="code/my-file.asm" data-title="Project · Language">View code</button>
```

To show several files as tabs, separate the paths with commas:
`data-code="code/smart-refill.asm, code/smart-refill.s"`.

The viewer loads the file with fetch, so it works on GitHub Pages or a
local server, not when index.html is opened by double-clicking.
