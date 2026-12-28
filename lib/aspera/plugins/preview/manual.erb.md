## Plugin: `preview`: Preview generator for AoC

The `preview` plugin is responsible for generating thumbnails (Office documents, images, videos) and video previews on storage, primarily for use within the Aspera on Cloud (AoC) application.
This plugin leverages the **Node API** of Aspera HSTS and requires:

- An Access Key
- The associated **storage root**

### Key Features and Options

You can configure several aspects of the preview generation process:

- File Detection Methods

  Define how new files requiring previews are identified.

- Video Preview Generation Methods
  
  Choose the approach for creating video previews (for example, transcoding options).

- Video Handling Parameters
  
  Fine-tune video processing, such as resolution, bitrate, and format.

Using <%=tool%> is an alternative to <https://github.com/IBM/aspera-on-cloud-file-previews>.

### Aspera Server configuration

Specify the previews folder as shown in:

<https://ibmaspera.com/help/admin/organization/installing_the_preview_maker>

By default, the `preview` plugin expects previews to be generated in a folder named `previews` located in the storage root.
On the transfer server execute:

```shell
PATH=/opt/aspera/bin:$PATH

asconfigurator -x "server;preview_dir,previews"
asnodeadmin --reload
```

> [!NOTE]
> The configuration `preview_dir` is **relative** to the storage root: no leading or trailing `/` is needed.
> Set the value to `previews`.

If another folder is configured on the HSTS, then specify it to <%=tool%> using the option `previews_folder`.

The HSTS Node API limits any preview file to a parameter: `max_request_file_create_size_kb` (1 KB is 1024 Bytes).
This size is internally capped to `1<<24` Bytes (16777216), that is, 16384 KB, that is, 16 MB.

To change this parameter in `aspera.conf`, use `asconfigurator`.
To display the value, use `asuserdata`:

```shell
asuserdata -a | grep max_request_file_create_size_kb
```

```text
  max_request_file_create_size_kb: "1024"
```

```shell
asconfigurator -x "server; max_request_file_create_size_kb,16384"
```

If you use a value different from `16777216`, then specify it using option `max_size`.

> [!NOTE]
> The HSTS parameter (`max_request_file_create_size_kb`) is in **kilo Bytes** while the generator parameter is in **Bytes** (factor of 1024).

### External tools: Linux

<%=tool%> requires the following external tools available in the `PATH`:

- **ImageMagick** v7+: `magick` (for tools: `convert` and `composite`)
- **OptiPNG** : `optipng`
- **FFmpeg** : `ffmpeg` `ffprobe`
- **LibreOffice** : `unoconv`
- **Poppler** : `pdftoppm` (recommended: PDF and office documents, see [PDF: `pdftoppm`](#pdf-pdftoppm))
- **librsvg** : `rsvg-convert`, **Ghostscript** : `gs`, and on Linux **bubblewrap** : `bwrap` (optional: SVG, PostScript and EPS, see [Sandbox: SVG, PostScript, EPS](#sandbox-svg-postscript-eps))

Installation is shown here for Red Hat/Rocky Linux.

Other OSes should work as well, but are not tested.

To check if all tools are found properly, execute:

```shell
<%=cmd%> preview check
```

#### Image: ImageMagick and `optipng`

```shell
dnf install -y ImageMagick optipng
```

You may also install `ghostscript` which adds fonts to ImageMagick.
Prefer ImageMagick version >=7.
More info on ImageMagick at <https://imagemagick.org/>
Available fonts, used to generate PNG for text, can be listed with:

```shell
magick identify -list font
```

The font of option `thumb_text_font` is checked when the command starts: if it is missing, the command fails.
Set another font of the list, or skip the previews of texts: `--skip.types=@list:,plaintext`.

If your OS has only ImageMagick v6, then you can create a script called `magick` and add it to your `PATH`:

```shell
#!/bin/bash
exec "$@"
```

Make it executable:

```shell
chmod a+x /usr/local/bin/magick
```

#### Video: FFmpeg

The installation of `ffmpeg` depends on the distribution of Linux.
On Rocky Linux, you can install `ffmpeg` with:

```shell
dnf install ffmpeg-free
```

Or check which package provides it with:

```shell
dnf provides ffmpeg
```

Another method is to download and install the latest released version of `ffmpeg` with static libraries from [https://johnvansickle.com/ffmpeg/](https://johnvansickle.com/ffmpeg/)

```shell
curl -s https://johnvansickle.com/ffmpeg/releases/ffmpeg-release-amd64-static.tar.xz|(mkdir -p /opt && cd /opt && rm -f ffmpeg /usr/bin/{ffmpeg,ffprobe} && rm -fr ffmpeg-*-amd64-static && tar xJvf - && ln -s ffmpeg-* ffmpeg && ln -s /opt/ffmpeg/{ffmpeg,ffprobe} /usr/bin)
```

To uninstall above manual installation:

```shell
rm -rf /opt/ffmpeg* /usr/bin/{ffmpeg,ffprobe}
```

#### PDF: `pdftoppm`

`pdftoppm` of poppler converts the first page of PDF files, and of office documents (converted to PDF by LibreOffice): it reads only PDF.
Without it, ImageMagick converts PDF with Ghostscript (package `ghostscript`), which also runs PostScript programs, and a warning is logged.

```shell
dnf install -y poppler-utils
```

#### Sandbox: SVG, PostScript, EPS

SVG and PostScript files are like programs: they can read other files, and PostScript is a programming language.
They are converted only by a program isolated by the operating system, in a sandbox:

| Operating system | Sandbox                                                          |
|------------------|------------------------------------------------------------------|
| Linux            | `bwrap` (bubblewrap)                                             |
| macOS            | `sandbox-exec` (part of macOS)                                   |
| Windows, AIX     | None: these files get the error image, as an image that cannot be converted |

`rsvg-convert` (librsvg) converts SVG, and `gs` (Ghostscript) converts PostScript and EPS:

```shell
dnf install -y bubblewrap librsvg2-tools ghostscript
```

With `apt`: packages `bubblewrap`, `librsvg2-bin` and `ghostscript`.
On macOS, with Homebrew: `librsvg` and `ghostscript`.

The programs, and `bash` for the check of the sandbox, must be in `PATH`, and installed in the folders of the system packages (`/usr/bin`, `/usr/local/bin`), of Homebrew or of MacPorts: a program in another folder is not used.

At its first use, <%=tool%> checks that the sandbox works: a program in it can use its folder, but cannot read nor write another file, nor connect to the network.
If it does not work, the log tells why, and these files get the error image: they are never converted without sandbox, and there is no option for that.
`preview check` does this check too, and tells which programs are missing.

> [!NOTE]
> `bwrap` needs the user namespaces of Linux, that some systems do not allow to users other than `root` (e.g. `user.max_user_namespaces`, or Ubuntu 24.04, see below), nor do containers with their default settings.
> In a container where <%=tool%> is the main process, use option `--init` of `docker run` or `podman run`: else a program stopped after its maximum time (60 seconds) leaves an ended process (zombie) until <%=tool%> ends.

It works with the default settings of Rocky Linux 9 (with SELinux) and Ubuntu 26.04.
On Ubuntu 24.04, AppArmor refuses it (`bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted`): enable the profile that Ubuntu provides for `bwrap`:

```shell
sudo apt-get install -y apparmor-profiles
sudo cp /usr/share/apparmor/extra-profiles/bwrap-userns-restrict /etc/apparmor.d/
sudo apparmor_parser -r /etc/apparmor.d/bwrap-userns-restrict
```

To skip these files, and all other images: `--skip.types=image`.

#### Office: `unoconv` and LibreOffice

To skip office document preview generation, use option: `--skip.types=office`

The generation of previews is based on LibreOffice's `unoconv`.

- RHEL 8/Rocky Linux 8+

```shell
dnf install unoconv
```

- Amazon Linux

```shell
amazon-linux-extras enable libreoffice
yum clean metadata
yum install libreoffice-core libreoffice-calc libreoffice-opensymbol-fonts libreoffice-ure libreoffice-writer libreoffice-pyuno libreoffice-impress
wget https://raw.githubusercontent.com/unoconv/unoconv/master/unoconv
mv unoconv /usr/bin
chmod a+x /usr/bin/unoconv
```

### Configuration

The preview generator should be executed as a non-root user.
When using object storage, any user can be used, but when using local storage it is usually better to use the user `xfer`, as uploaded files are under this identity: this ensures proper access rights.
The following procedure uses `xfer` as the running user.

Like any <%=tool%> commands, options can be passed on command line or using a configuration [Option Preset](#option-preset).
The configuration file must be created by the same user that runs the generator, so that it is used at runtime.

The `xfer` user has a special protected shell: `aspshell`, so to update the configuration and when changing identity, specify an alternate shell.
For example:

```shell
su -s /bin/bash - xfer

<%=cmd%> config preset set <%=ph :preview_preset_name%> @: url=https://localhost:9092 username=<%=ph :access_key%> password=<%=ph :secret%> skip.types=office lock.port=12346

<%=cmd%> config preset set default preview <%=ph :preview_preset_name%>
```

This example assumes that Office file generation is disabled. Remove `--skip.types=office` if needed.
`lock.port` prevents concurrent execution of generation when using a scheduler.

One can check if the access key is well configured using:

```shell
<%=cmd%> -P<%=ph :preview_preset_name%> node browse /
```

This shall list the contents of the storage root of the access key.

### Options for generated files

When generating preview files, the following options can be modified on command line (or in a preset):

<%=schema_to_table('preview')%>

For video preview with method `reencode`, the whole set of `ffmpeg` options can be overridden with option `reencode_ffmpeg`: it is a `Hash` with two keys: `in` and `out`, each is an `Array` with the native options to `ffmpeg`.
As these options can read and write any local file, `reencode_ffmpeg` is available at security level `low` only.

### Execution

<%=tool%> intentionally supports only a **one shot** mode (no infinite loop) in order to avoid having a hanging process or using too many resources (calling REST API too quickly during the scan or event method).
It needs to be run on a regular basis to create or update preview files.
For that use your best reliable scheduler, see [Scheduler](#scheduler).

Typically, for **Access key** access, the system/transfer user is `xfer`.
To be consistent and generate the appropriate access rights, run the generation process as user `xfer`.

To run a one-shot test using the configuration previously created:

```shell
su -s /bin/bash - xfer
```

Or:

```shell
sudo -u xfer /bin/bash
```

Then:

```shell
<%=cmd%> preview scan --overwrite=always
```

When the preview generator is first executed, it creates a file `.aspera_access_key` in the previews folder, which contains the access key used.
On subsequent runs, it reads this file and checks that previews are generated for the same access key, else it fails.
This is to prevent clash of different access keys using the same root.

### Configuration for Execution in scheduler

Details are provided in section [Scheduler](#scheduler).

Shorter commands can be specified if a configuration preset was created as shown previously.

For example, the timeout value can be differentiated depending on the command: event versus scan:

```shell
case "$*" in *trev*) tmout=10m ;; *) tmout=30m ;; esac
```

### Candidate detection for creation or update (or deletion)

<%=tool%> generates preview files using those commands:

- `trevents` : only recently uploaded files will be tested (transfer events)
- `events` : only recently created or modified files will be tested (file events)
- `scan [path]` : generate previews for a file or recursively scan a folder. The default path is the access key&apos;s **storage root**. A file or folder can also be selected with `%id:<file_id>`.
- `test` : test using a local file

`scan`, `events` and `trevents` do not stop on a file that fails: the error is logged (level `error`), and the result of the command gives the number of previews generated, of previews replaced with the error image (the file cannot be converted), and of files that failed (no preview), for example `scan finished (previews generated: 12, files failed: 1)`.

At [security level](#security-level) `medium`, files are read and written on the local storage in `allowed_paths` and `writable_paths`.
With the access by the Node API, nothing is to be declared: files are downloaded in a temporary folder of the command.

Use `--filter` with `scan`, `events`, or `trevents` to select files by name. It accepts a glob string, a regular expression using `@re:`, or a Proc using `@ruby:`. For example:

```shell
<%=cmd%> preview scan /videos --filter='*.mp4'
<%=cmd%> preview scan %id:<file_id>
<%=cmd%> preview scan /videos --filter='@ruby:->(f){f["name"].end_with?(".mp4")}'
```

Once candidates are selected, a preview is always generated if it does not already exist; if a preview already exists, generation depends on the value of option `overwrite`:

- `always` : preview is always generated, even if it already exists and is newer than original
- `never` : preview is generated only if it does not exist already
- `mtime` : preview is generated only if the original file is newer than the existing

The previews of deleted files are deleted:

- by `events`, with the event of the deletion of the file.
- by `scan` of the storage root (the default path): the previews of the files that no longer exist, e.g. deleted while `events` was not used.
  The preview of a file that the scan did not find (e.g. in a folder of `skip.folders`) is kept if the file exists.
  The scan of a folder or of a file does not delete previews.

`trevents` does not delete previews.

If the `scan` or `events` detection method is used, then `skip.folders` can be used to skip some folders.
It expects a list of paths relative to the storage root (docroot), starting with a slash, for example:

```shell
<%=cmd%> preview scan --skip.folders=/not_here
```

The option `folder_reset_cache` forces the node service to refresh folder contents using various methods.

See the following section for details.

### Preview File types

Two types of preview can be generated:

- `png`: thumbnail
- `mp4`: video preview (only for video)

Use `skip.formats` to skip generation of formats, e.g. `--skip.formats=mp4`.

### Supported input Files types

The preview generator supports rendering of those file categories:

- `image`
- `pdf`
- `plaintext`
- `office`
- `video`

To avoid generation for some categories, specify a list using `skip.types`, for example, `--skip.types=office` or `--skip.types=@list:,office,video`.

Option `skip` groups these keys (use `--skip=help` to display its schema): options `skip_folders`, `skip_format` and `skip_types` are deprecated.

Each category has a specific rendering method to produce the PNG thumbnail.

The mp4 video preview file is only for category `video`.

By default, the Mime type used for conversion is the one returned by the Node API, based on file name extension.

It is also possible to detect the MIME type using option `detect_mime`.
To use it, set option `detect_mime` to `yes`: `--detect-mime=yes`.

In this case the `preview` command will first analyze the file content using gem `marcel`, and if no match, will try by extension.

### Restrictions on the files of the storage

The files of the storage come from anybody who can upload, and their previews can be read by the users of the storage.
So, at any security level, the tools do not choose by themselves how to read a file, and read no other local file:

- **Image**: the format is found in the content of the file, not in its name (except for [a few formats](#images-of-the-preview-server)), and given to ImageMagick.
  The formats are the same as for the images of the preview server: see [this list](#images-of-the-preview-server).
  ImageMagick reads the file through a link with a fixed name: `*`, `?`, `[...]` and `%d` in a name are not expanded.
  Other images get the error image. Fonts, and other formats that ImageMagick converts with external programs, are not previewed.
- **SVG** (also compressed: `.svgz`), **PostScript** and **EPS** (first page): converted to PNG in a sandbox, else they get the error image, see [Sandbox: SVG, PostScript, EPS](#sandbox-svg-postscript-eps).
  The program that reads the file:
  - has no network, starts no other program, does not see the other processes, and has none of the environment variables of <%=tool%>
  - reads only a copy of the file, in a temporary folder, and the libraries, fonts and data of the installed programs: not the storage, nor home folders, nor the configuration
  - writes only in this temporary folder
  - is stopped after 60 seconds, and cannot write a file of more than 256 MiB; on Linux, it has at most 2 GiB of memory

  Images and other files that a SVG refers to are not displayed.
  The file has at most 128 MiB, also once decompressed. The PNG is not trusted: it is checked (120 million pixels at most), then converted by ImageMagick as other images.
- **Text**: the first 100 lines (at most 64 KiB) are written to a file that ImageMagick reads as text: they are rendered as they are (invalid UTF-8 is replaced with `?`).
- **PDF**, and office documents converted to PDF: the file starts with `%PDF-`, and is converted with `pdftoppm` (see [PDF: `pdftoppm`](#pdf-pdftoppm)), else with ImageMagick and Ghostscript.
- **ImageMagick** runs with a security policy given by <%=tool%>: only the formats of the conversion, no external program (except Ghostscript for PDF without `pdftoppm`), no network access, no file name read in a file.
  The policies of the system and of the user (`policy.xml`, also in the folders of environment variable `MAGICK_CONFIGURE_PATH`) also apply, after this one: they can refuse more formats, but do not allow there the formats or programs that this policy refuses.
  <%=tool%> checks once that ImageMagick applies its policy: if not (for example on Windows, or when a policy of the system allows all formats), images, text, and PDF without `pdftoppm`, get the error image, and the log tells why.
- **Video**: `ffmpeg` and `ffprobe` read only the local file, in a format of video or audio container found in its content (MP4, QuickTime, Matroska, WebM, AVI, MPEG-TS, MPEG-PS, ASF, MXF, Ogg, FLV, DV, GXF, raw streams...): not a list of files (`concat`, HLS, DASH) nor a sequence of images, which open other files.
- **Office documents** are converted by LibreOffice with the settings of the user that runs <%=tool%>: keep macros disabled (the default).
- **Time**: a tool that is not finished after 600 seconds is stopped, with the processes that it started (on Windows: only the tool), and the file gets the error image.
  Option `tool_timeout` (in seconds) changes this maximum, for example if `reencode_ffmpeg` converts whole videos.
  It applies to each execution of a tool: some previews need several.
  It is available at security level `low` only, or in the configuration.

### Generation: Read source files and write preview

Thumbnails and video previews are generated using standard open source tools and stored together in the storage root under the folder specified by option `previews_folder`.
Those tools require that original files are accessible in the local file system and also write generated files on the local file system.
Nevertheless, <%=tool%> may or may not have direct file system access to the access key storage root.

<%=tool%> provides 2 ways to read and write files with the option: `root_url`:

- Using direct access to the local file system.
- Using Aspera to transfer files between the storage and the <%=tool%> server.

| `root_url`    | Description |
|---------------|-------------------------------------------------------------------------------|
| `<empty>`     | (Default) If the access key storage type is `local`, then the storage root is used as the main folder.<%=br%>This assumes that <%=tool%> runs on the same system as HSTS, or has access through a common "mount".<%=br%>Else, remote access is assumed. |
| `aspera:`     | Source files are **downloaded** to a temporary directory, and preview files are **uploaded** to the storage.<%=br%>Two transfers are performed using Aspera: one download transfer for source files, one upload transfer for preview files. |
| `file:///<path>` | Files are accessed from the specified path locally. |

### Video player server

The mp4 previews above are short extracts, generated in advance.
The command `server` starts a web server that plays a whole video in a browser, also in formats that browsers do not support (for example MXF or ProRes), without preparation: `ffmpeg` transcodes it while it is watched.
It does not use the Node API, nor the other options of plugin `preview`.

It also converts images to WebP, so that a browser shows formats that it does not support, or large photos, without download of the original: see [Images](#images-of-the-preview-server).

It is intended to run close to the storage of HSTS, behind a web application that decides who can watch a video:

1. The application opens a session for a video, with the key of the server (`api_key`).
1. The server replies with the address of a playlist (HLS).
1. The application gives this address to its web page, and the browser plays it directly from the server: natively in Safari, or with a library such as `hls.js`.
1. The application closes the session, else it is closed after `idle_sec` seconds without request.

> [!NOTE]
> `ffmpeg` and `ffprobe` are required, with an H.264 encoder (see [Video: FFmpeg](#video-ffmpeg)).
> ImageMagick is required for images only (see [Image: ImageMagick and `optipng`](#image-imagemagick-and-optipng), `optipng` is not used): it is checked when the server starts, and the log tells if it is missing.

It takes an optional `Hash` argument with the following parameters:

<%=schema_to_table('preview_server')%>

For details on `url` and HTTPS, see [Web service](#web-service).

Start the server, it runs until interrupted:

```shell
<%=cmd%> preview server @json:'{"url":"http://localhost:8080","api_key":"<%=ph :api_key%>","docroot":"/data/aspera"}'
```

Then, open a session:

```shell
curl -H 'Authorization: Bearer <%=ph :api_key%>' -H 'Content-Type: application/json' -d '{"type":"file","path":"/folder/video.mxf"}' http://localhost:8080/sessions
```

Endpoints:

| Verb     | Path                      | Client      | Action                                                                                          |
|----------|---------------------------|-------------|-------------------------------------------------------------------------------------------------|
| `POST`   | `/sessions`               | Application | Open a video. Returns `id`, `playlist` (path on this server), and information on the video.     |
| `DELETE` | `/sessions/{id}`          | Application | Close the session.                                                                              |
| `POST`   | `/images`                 | Application | Convert an image. Returns the image in WebP, there is no session.                               |
| `GET`    | `/play/{id}/index.m3u8`   | Browser     | Playlist, and the files it refers to. No key: the random `id` gives the right to play the video. |
| `GET`    | `/health`                 | Monitoring  | Status of the server.                                                                           |

The file [`server_api.yaml`](https://github.com/IBM/aspera-cli/blob/main/lib/aspera/plugins/preview/schemas/server_api.yaml) describes this API in detail (OpenAPI 3.1): fields, headers, statuses, error codes and limits.

The body of `POST /sessions` and `POST /images` describes the source:

| Type   | Parameters | Access |
|--------|------------|--------|
| `file` | `path` | File in the folder `docroot`. Paths leading out of it, also through symbolic links, are rejected. |
| `ascp` | `path`, `size`, and the parameters `remote_host`, `remote_user`, `ssh_port`, `fasp_port` and `token` of a download transfer spec | Only the parts of the file that are needed are downloaded from HSTS, with one `ascp` session per video or image. `ascp` must be installed. |

In case of error, the body of the response gives one of these codes:

| HTTP | Code                   | Cause                                                  |
|------|------------------------|--------------------------------------------------------|
| 400  | `invalid_request`      | The body is not JSON.                                  |
| 400  | `invalid_source`       | The description of the source is not valid.            |
| 401  | `unauthorized`         | Missing or wrong key.                                  |
| 404  | `not_found`            | No such file, or no such session.                      |
| 422  | `format_not_supported` | Not a video or an image, or a format that is not supported. |
| 502  | `source_unavailable`   | The file cannot be read, for example token refused.    |
| 503  | `engine_busy`          | `max_sessions` videos are already played, or `max_images` images are being converted. |
| 504  | `source_too_slow`      | The video could not be opened, or the image converted, in about 25 seconds. |

Supported containers: MP4, MOV, MXF, MKV, WebM, AVI, MPEG-TS, MPEG-PS and ASF (WMV).
A recording without duration (for example a live recording in MKV, WebM or WMV) is refused with `format_not_supported`.

With a source of type `ascp`, a video opens in a few seconds, and so does a jump to another time, also for a video of several hours.
Exceptions, because the file does not have the index that gives the position of its parts:

| File                                                       | Long video, with `ascp`                    |
|------------------------------------------------------------|--------------------------------------------|
| Fragmented MP4 or MOV without index (`sidx` or `mfra`)     | May not open in time (`source_too_slow`)   |
| MXF with many partitions, without Random Index Pack        | May not open in time (`source_too_slow`)   |
| MKV or WebM without cues                                   | Opens, but a jump can take minutes or fail |
| MPEG-PS                                                    | Opens, a jump takes about 10 seconds       |

The video is transcoded to H.264 (720 lines at most) and AAC stereo.
Transcoding uses a lot of CPU: adapt `max_sessions` and `threads` to the number of cores.
The transcoded parts are kept in the temporary folder until the end of the session: about 1.4 GB per hour watched.

> [!WARNING]
> An application that has the key can play any video, and see any image, of `docroot`: it shall check the rights of its users.
> When the web page is served from another origin, set `allowed_origin`.

#### Images of the preview server

```shell
curl -H 'Authorization: Bearer <%=ph :api_key%>' -H 'Content-Type: application/json' -d '{"type":"file","path":"/folder/photo.tif"}' -o photo.webp http://localhost:8080/images
```

The image is reduced to fit in 2560 x 2560 pixels, never enlarged, and turned as its EXIF orientation tells.
Colors are converted to sRGB, transparency is kept, and metadata (EXIF, GPS position) are removed.
Of a file with several images, only the first one is converted; the layers of a PSD or XCF are merged.
Headers `X-Image-Width`, `X-Image-Height` and `X-Image-Codec` describe the original.

Not available on Windows: an error is returned, and the log of the server tells why.

Supported formats, when the installed ImageMagick reads them (`magick convert -list format`):

| Use                | Formats |
|--------------------|---------|
| Web, photo         | JPEG, PNG, GIF, BMP, WebP, HEIC, AVIF, JPEG 2000, TIFF, QOI |
| Edition            | PSD, XCF |
| Cinema, HDR        | DPX, Cineon, EXR, Radiance HDR |
| Medical, astronomy | DICOM, FITS |
| Other              | TGA, ICO, CUR, PCX, SGI, Sun Raster, DDS, PBM, PGM, PPM, PAM, PFM |
| Camera RAW         | DNG, CR2, CR3, NEF, ARW, PEF, ORF, RAF, RW2 (ImageMagick built with LibRaw) |

Other formats, such as SVG, PostScript and PDF, are always refused.

The images can come from anybody, so ImageMagick (version 6 or 7) runs with restrictions:

- The format is found in the content of the file, not chosen by ImageMagick. The extension is also needed for TGA, ICO, CUR and PCX, whose content has no signature, and for DNG, CR2, NEF, ARW and PEF, whose content is TIFF.
- A security policy, given by the server, allows only these formats, and no external program nor network access.
  The policy of the system (`policy.xml`) also applies, after this one: it can refuse more formats or lower the limits, but do not allow there the formats that this policy refuses.
- An image has at most 512 MiB and 120 million pixels, and is converted in about 25 seconds, transfer included.

A conversion uses up to 2 GiB of memory for the largest images (about 10 to 16 bytes per pixel): adapt `max_images` to the memory of the server.

<%=include_commands_for_plugin(:preview)%>

