# PDF theme

Theme of [gfm2pdf-toolchain](https://github.com/laurent-martin/gfm2pdf-toolchain) for the PDF documents of
`aspera-cli` and of other IBM Aspera projects: images at the top and bottom of the cover and last pages, and fonts
IBM Plex Sans and IBM Plex Mono.

A project selects it by name with the env var or `make` variable `GFM2PDF_THEME`, and the folder that contains it with
`GFM2PDF_THEME_PATH` (gfm2pdf-toolchain 2.x), e.g.:

```shell
export GFM2PDF_THEME_PATH=$ASPERA_CLI_HOME/build/doc
export GFM2PDF_THEME=pdf_theme
```
