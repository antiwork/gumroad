# frozen_string_literal: true

# Unpacks a promoted build into builds/<product_id>/<number>/site/, the prefix the player serves.
# The zip is seller-supplied, so every entry is treated as hostile: the path is confined to the
# site prefix (no absolute paths, no `..`, no backslashes, no symlinks) and the unpack stops as
# soon as the file count or the total uncompressed size passes its limit, so a zip bomb cannot
# fill the bucket or the disk. The size an entry declares in the archive is never trusted.
#
# A zip whose files all sit inside one top-level folder is unpacked from the inside of that folder,
# so `game/index.html` plays the same as a zip whose index.html is at its root. macOS Finder's
# Compress also adds a top-level `__MACOSX/` of AppleDouble (`._*`) files when the files carry
# extended attributes; it is never written and is not a second top-level entry. Every other layout
# is a bad build: no index.html once the wrapping folder is stripped, or more than one top-level entry.
#
# The entry count and the metadata bytes an archive's central directory actually holds are measured
# before the archive is opened, because rubyzip reads every record in it into memory on open.
class ProductBuilds::UnpackSiteService
  class UnpackError < StandardError; end

  ENTRY_NAME_MAX_LENGTH = 100
  S3_KEY_MAX_BYTES = 1_024
  UNREADABLE_ARCHIVE = "The zip could not be read, so there is nothing to play."
  FINDER_METADATA_FOLDER = "__MACOSX"
  # Unproven sellers' builds with these pages are held for support review.
  PHISHING_WORDS = /\b(log\s*in|sign\s*in|verify|verification|payouts?|wallet|seed phrase|recovery phrase|bank account|paypal)\b/i
  CREDENTIAL_PAGE_HELD = "This build has a page that asks for a password or sign-in details, so it needs a quick review before it can go live. Contact support and we'll take a look."

  # rubyzip holds every central-directory record in memory the moment the archive is opened, so the
  # directory is walked here first, with the budgets a build may hold. Counting entries alone would
  # not bound that: one record can carry a 64 KB name, so the bytes the records occupy are budgeted
  # too. The walk reads exactly the directory rubyzip will read — the record it picks, the count it
  # declares, in the window it searches for that record — so what was measured and what gets loaded
  # cannot be two different things: an archive whose directory does not match its own description is
  # rejected instead of opened.
  CENTRAL_DIRECTORY_ENTRY_SIGNATURE = "PK\x01\x02".b
  CENTRAL_DIRECTORY_ENTRY_FIXED_SIZE = 46
  # Where a central-directory record keeps the offset of its entry's local header.
  CENTRAL_LOCAL_HEADER_OFFSET_FIELD = 42
  LOCAL_ENTRY_SIGNATURE = "PK\x03\x04".b
  LOCAL_ENTRY_FIXED_SIZE = 30
  # Where a local header keeps the lengths of its name and its extra field.
  LOCAL_NAME_LENGTH_FIELD = 26
  EOCD_FIXED_SIZE = 22
  ZIP64_EOCD_FIXED_SIZE = 56
  # A classic record field holding this value means "read the ZIP64 record for it".
  ZIP64_MARKER_16 = 0xFFFF
  ZIP64_MARKER_32 = 0xFFFFFFFF
  ZIP64_EXTRA_FIELD_ID = 0x0001
  EOCD_SIGNATURE = "PK\x05\x06".b
  ZIP64_EOCD_SIGNATURE = "PK\x06\x06".b
  ZIP64_EOCD_LOCATOR_SIGNATURE = "PK\x06\x07".b
  # rubyzip decides which of the two end-of-directory records an archive has by looking for their
  # signatures in this many bytes of the archive's tail, so the same window is read here: the walk
  # has to pick the same record, or it measures a directory rubyzip would not read. It is rubyzip 3's
  # MAX_END_OF_CD_SIZE: the longest zip comment, the classic record and the ZIP64 locator.
  MAX_ZIP_COMMENT_SIZE = 65_535
  ZIP64_EOCD_LOCATOR_SIZE = 20
  EOCD_SEARCH_WINDOW = MAX_ZIP_COMMENT_SIZE + EOCD_FIXED_SIZE + ZIP64_EOCD_LOCATOR_SIZE
  # Room for the folder entries an archive carries on top of the files they hold.
  ARCHIVE_ENTRY_SLACK = 1_024
  # 5000 files at ~100 bytes of directory record each is about half a megabyte, so this leaves an
  # order of magnitude of headroom for the extras real zips carry while still bounding the memory a
  # hostile archive can make the worker hold.
  ARCHIVE_METADATA_BYTE_BUDGET = 8.megabytes
  LOCAL_METADATA_BYTE_BUDGET = ARCHIVE_METADATA_BYTE_BUDGET
  # What rubyzip reads from the archive at a time. A chunk runs past the entry that asked for it, so
  # it is also what each entry costs the read budget below.
  ARCHIVE_READ_CHUNK = 32_768
  # An archive whose directory does not hold the records it says it does is not one rubyzip can read
  # back the way it describes itself, so it is rejected before it is opened.
  MALFORMED_DIRECTORY = "The zip's directory does not hold the entries it says it does, so it cannot be unpacked."

  # What the unpack has read out of the archive. One object per archive, shared by every copy of the
  # archive IO: rubyzip dups that IO for each entry it opens, so a counter held by the IO would only
  # ever see one entry's reads.
  class ReadBudget
    def initialize(limit)
      @limit = limit
      @read = 0
    end

    def add(bytes)
      @read += bytes
      return if @read <= @limit

      raise UnpackError, "The zip reads more of its own bytes than a build can hold."
    end
  end

  # The archive as rubyzip sees it: every byte it reads is counted, so an archive that points several
  # of its entries at the same bytes cannot decompress them once per entry.
  class BoundedArchive
    def initialize(io, budget, copies = [])
      @io = io
      @budget = budget
      @copies = copies
    end

    def read(length = nil, outbuf = nil)
      data = length ? @io.read(length) : @io.read
      @budget.add(data.bytesize) if data
      outbuf ? outbuf.replace(data.to_s) : data
    end

    # rubyzip dups the archive for each entry it opens and can raise before handing that copy back,
    # so every copy is kept to be closed with the archive.
    def dup
      copy = self.class.new(@io.dup, @budget, @copies)
      @copies << copy
      copy
    end

    def close_copies = @copies.each { _1.close unless _1.closed? }
    def size = @io.size
    def tell = @io.tell
    def seek(*args) = @io.seek(*args)
    def eof = @io.eof
    def eof? = @io.eof
    def close = @io.close
    def closed? = @io.closed?
  end

  def self.perform(build) = new(build).perform

  def initialize(build)
    @build = build
  end

  def perform
    return build if build.site_ready?

    Tempfile.create(["build", ".zip"]) do |zip_file|
      zip_file.binmode
      download(zip_file)
      unpack(zip_file.path)
    end
    build
  rescue StandardError => e
    # A failed unpack must leave nothing behind: a half-written site/ would be served once the
    # player exists. A rejected zip is recorded; any other error is left to the job's retry.
    delete_written_files
    build.update!(site_unpack_error: e.message) if e.is_a?(UnpackError)
    raise
  end

  private
    attr_reader :build

    def written_keys
      @written_keys ||= []
    end

    def delete_written_files
      return if written_keys.empty?

      # Not rescued: a key left behind would be served, so a failed delete fails the run and the retry cleans up.
      S3Deleter.delete!(written_keys)
      written_keys.clear
    end

    def download(zip_file)
      Aws::S3::Client.new.get_object(bucket: S3_BUCKET, key: build.storage_key, response_target: zip_file.path)
    end

    def unpack(zip_path)
      entries = check_directory(zip_path)

      s3 = Aws::S3::Client.new
      file_count = 0
      byte_size = 0
      has_index = false

      archive = File.open(zip_path, "rb")
      bounded = BoundedArchive.new(archive, ReadBudget.new(archive_read_budget(archive.size, entries)))
      begin
        # The archive is handed to rubyzip through a counter, so the whole unpack is bounded by what
        # it reads out of it: opening it by path would give rubyzip an IO of its own, unmeasured.
        zip = reading_archive { Zip::File.open_buffer(bounded) }

        files = zip.reject(&:directory?)
        # Every entry is checked before anything is copied, so a zip rejected for its layout or its
        # names does not leave a half-written site behind. Finder's metadata gets the same name and
        # symlink checks as every other entry before it is dropped, so it cannot slip a hostile
        # entry past them.
        names = files.map { normalize_entry_name(_1.name) }
        if (symlink = files.find(&:symlink?))
          raise UnpackError, "A build cannot contain symlinks: #{shown(symlink.name)}."
        end
        # Seeking to a local header past the end can raise EINVAL on some filesystems, which would read
        # as a disk error and be retried.
        raise UnpackError, UNREADABLE_ARCHIVE if files.any? { _1.local_header_offset >= archive.size }

        site = files.zip(names).reject { |_, name| name.start_with?("#{FINDER_METADATA_FOLDER}/") }
        folder = folder_to_strip(site.map(&:last))
        site = site.map { |entry, name| [entry, relative_entry_name(name, folder)] }

        site.each do |entry, path|
          raise UnpackError, "A build can have at most #{ProductBuild::MAX_SITE_FILES} files." if file_count >= ProductBuild::MAX_SITE_FILES

          written = copy_entry(entry, path, s3, ProductBuild::MAX_SITE_BYTE_SIZE - byte_size)
          file_count += 1
          byte_size += written
          has_index = true if path == "index.html"
        end
      ensure
        bounded.close_copies
        archive.close
      end

      raise UnpackError, "The zip has no index.html at its root, so there is nothing to play." unless has_index

      build.update!(site_unpacked_at: Time.current, site_file_count: file_count, site_byte_size: byte_size, site_unpack_error: nil)
    end

    # rubyzip raises plain NoMethodError and TypeError on some malformed records, not only Zip::Error,
    # so anything it raises while reading the archive is a rejected zip. Those are reported too: a bug of
    # ours here would otherwise look like a run of bad zips. Local disk errors stay retryable.
    def reading_archive
      yield
    rescue UnpackError, SystemCallError
      raise
    rescue StandardError => e
      ErrorNotifier.notify(e) unless e.is_a?(Zip::Error) || e.is_a?(Zlib::Error)
      raise UnpackError, UNREADABLE_ARCHIVE
    end

    # What the unpack may read out of the archive: the archive itself, plus one 32 KB chunk per
    # entry, because the chunk rubyzip reads for an entry runs past it. A build's entries read their
    # own bytes once, so an archive that reads far past this has pointed its entries at the same
    # data, which would otherwise be decompressed once per entry.
    def archive_read_budget(archive_size, entries) = (archive_size + (entries * ARCHIVE_READ_CHUNK)) * 2

    # The entries a build may hold: its files, plus the folder entries an archive carries for them.
    def max_archive_entries = ProductBuild::MAX_SITE_FILES * 2 + ARCHIVE_ENTRY_SLACK

    # Walks the archive's directory without opening it, which is the memory rubyzip is about to spend:
    # the records it holds there are counted and measured, and the walk stops as soon as either budget
    # is passed. A record's name and comment lengths are read from the record itself, which is why the
    # bytes are budgeted next to the count: a handful of entries can carry megabytes of names. Returns
    # the entries found, which is what the read budget is worked out from.
    def check_directory(zip_path)
      File.open(zip_path, "rb") do |file|
        directory = zip_directory(file)
        walk_directory(file, directory[:offset], directory[:entries])
      end
    end

    # The directory rubyzip will read, as the end-of-directory record it picks describes it: where the
    # records start and how many of them there are. Reading the archive's own description is what
    # keeps the walk and the load from disagreeing — the records are still measured from the record
    # itself, never trusted, but the count says how many have to be there for the archive to be one
    # rubyzip would read at all.
    def zip_directory(file)
      window_start = [file.size - EOCD_SEARCH_WINDOW, 0].max
      file.seek(window_start)
      tail = file.read

      # rubyzip takes the last classic record in the window, and uses it alone unless one of its
      # fields holds a ZIP64 marker: a ZIP64 record next to a complete classic one is ignored.
      eocd = tail.rindex(EOCD_SIGNATURE)
      raise UnpackError, UNREADABLE_ARCHIVE unless eocd
      raise UnpackError, UNREADABLE_ARCHIVE if eocd + EOCD_FIXED_SIZE > tail.bytesize

      disk, directory_disk, disk_entries, entries, directory_size, offset = tail[eocd + 4, 16].unpack("vvvvVV")
      complete = [disk, directory_disk, disk_entries, entries].exclude?(ZIP64_MARKER_16) &&
                 [directory_size, offset].exclude?(ZIP64_MARKER_32)
      return { offset:, entries: } if complete

      # Otherwise it takes the last ZIP64 locator before the classic record, and the last ZIP64
      # record before that locator, or the one the locator points at when none is in the window.
      locator = tail.rindex(ZIP64_EOCD_LOCATOR_SIGNATURE, eocd)
      raise UnpackError, UNREADABLE_ARCHIVE unless locator

      zip64 = tail.rindex(ZIP64_EOCD_SIGNATURE, locator)
      record = if zip64
        raise UnpackError, UNREADABLE_ARCHIVE if locator < zip64 + ZIP64_EOCD_FIXED_SIZE

        tail[zip64, ZIP64_EOCD_FIXED_SIZE]
      else
        record_at = tail[locator + 8, 8]&.unpack1("Q<")
        raise UnpackError, UNREADABLE_ARCHIVE unless record_at

        # rubyzip reads everything up to the locator in a single allocation.
        record_size = window_start + locator - record_at
        raise UnpackError, UNREADABLE_ARCHIVE unless record_size.between?(ZIP64_EOCD_FIXED_SIZE, ARCHIVE_METADATA_BYTE_BUDGET)

        file.seek(record_at)
        file.read(ZIP64_EOCD_FIXED_SIZE)
      end
      raise UnpackError, UNREADABLE_ARCHIVE unless record&.bytesize == ZIP64_EOCD_FIXED_SIZE && record.start_with?(ZIP64_EOCD_SIGNATURE)

      { offset: record[48, 8].unpack1("Q<"), entries: record[32, 8].unpack1("Q<") }
    end

    def walk_directory(file, offset, declared_entries)
      raise UnpackError, MALFORMED_DIRECTORY if offset.nil? || declared_entries.nil? || offset >= file.size

      file.seek(offset)
      entries = 0
      metadata_bytes = 0
      local_budget = ReadBudget.new(LOCAL_METADATA_BYTE_BUDGET)

      while entries < declared_entries
        header = file.read(CENTRAL_DIRECTORY_ENTRY_FIXED_SIZE)
        raise UnpackError, MALFORMED_DIRECTORY if header.nil? || header.bytesize < CENTRAL_DIRECTORY_ENTRY_FIXED_SIZE
        raise UnpackError, MALFORMED_DIRECTORY unless header.start_with?(CENTRAL_DIRECTORY_ENTRY_SIGNATURE)

        name_length, extra_length, comment_length = header[28, 6].unpack("vvv")
        record_size = CENTRAL_DIRECTORY_ENTRY_FIXED_SIZE + name_length + extra_length + comment_length
        raise UnpackError, MALFORMED_DIRECTORY if file.pos + record_size - CENTRAL_DIRECTORY_ENTRY_FIXED_SIZE > file.size
        entries += 1
        metadata_bytes += record_size
        raise UnpackError, "The zip has more entries than a build may hold." if entries > max_archive_entries
        raise UnpackError, "The zip's entry names and folders take up more room than a build may hold." if metadata_bytes > ARCHIVE_METADATA_BYTE_BUDGET

        name = file.read(name_length)
        extra = file.read(extra_length)
        file.seek(comment_length, IO::SEEK_CUR)
        raise UnpackError, UNREADABLE_ARCHIVE if name&.bytesize != name_length || extra&.bytesize != extra_length

        # rubyzip 3 normalizes backslashes and accepts truncated extra fields, so validate the
        # bytes from both headers before giving the seller's archive to it.
        normalize_entry_name(name, directory: name.end_with?("/"))
        fields = extra_fields(extra)
        check_local_entry(file, local_header_offset(header, fields), local_budget)
      end

      entries
    end

    # The extra field split into its blocks, by id. A block that runs past the end of the field is a
    # damaged record.
    def extra_fields(extra)
      fields = {}
      offset = 0
      while offset < extra.bytesize
        raise UnpackError, UNREADABLE_ARCHIVE if offset + 4 > extra.bytesize

        id, length = extra[offset, 4].unpack("vv")
        raise UnpackError, UNREADABLE_ARCHIVE if offset + 4 + length > extra.bytesize

        raise UnpackError, UNREADABLE_ARCHIVE if id == ZIP64_EXTRA_FIELD_ID && fields.key?(id)

        fields[id] ||= extra[offset + 4, length]
        offset += 4 + length
      end
      fields
    end

    # A record whose 32-bit offset holds the ZIP64 marker keeps the real offset in its ZIP64 extra
    # block, after the sizes that are marked the same way.
    def local_header_offset(header, fields)
      offset = header[CENTRAL_LOCAL_HEADER_OFFSET_FIELD, 4].unpack1("V")
      return offset unless offset == ZIP64_MARKER_32

      compressed_size, uncompressed_size = header[20, 8].unpack("VV")
      position = [uncompressed_size, compressed_size].count(ZIP64_MARKER_32) * 8
      offset = fields[ZIP64_EXTRA_FIELD_ID]&.byteslice(position, 8)
      raise UnpackError, UNREADABLE_ARCHIVE unless offset&.bytesize == 8

      offset.unpack1("Q<")
    end

    def check_local_entry(file, offset, budget)
      directory_position = file.pos
      raise UnpackError, UNREADABLE_ARCHIVE if offset >= file.size || offset + LOCAL_ENTRY_FIXED_SIZE > file.size

      file.seek(offset)
      budget.add(LOCAL_ENTRY_FIXED_SIZE)
      header = file.read(LOCAL_ENTRY_FIXED_SIZE)
      raise UnpackError, UNREADABLE_ARCHIVE unless header&.start_with?(LOCAL_ENTRY_SIGNATURE)

      name_length, extra_length = header[LOCAL_NAME_LENGTH_FIELD, 4].unpack("vv")
      budget.add(name_length + extra_length)
      raise UnpackError, UNREADABLE_ARCHIVE if file.pos + name_length + extra_length > file.size

      name = file.read(name_length)
      extra = file.read(extra_length)
      normalize_entry_name(name, directory: name.end_with?("/"))
      extra_fields(extra)
    ensure
      file.seek(directory_position) if directory_position
    end

    # Copies one entry into the build's site prefix, stopping as soon as it passes the bytes left in
    # the budget: the length the archive declares for the entry is not trusted.
    def copy_entry(entry, path, s3, remaining_bytes)
      Tempfile.create("entry") do |file|
        file.binmode
        copied = reading_archive { copy_entry_bytes(entry, file, remaining_bytes) }
        if copied > remaining_bytes
          raise UnpackError, "A build's files can unpack to at most #{ProductBuild::MAX_SITE_BYTE_SIZE / 1.gigabyte} GB."
        end
        if copied > ProductBuild::MAX_PAGE_BYTE_SIZE && ProductBuild::PAGE_EXTENSIONS.include?(File.extname(path).delete_prefix(".").downcase)
          raise UnpackError, "An HTML page can be at most #{ProductBuild::MAX_PAGE_BYTE_SIZE / 1.megabyte} MB: #{shown(path)}."
        end

        check_credential_page!(file, path)
        file.rewind
        key = "#{build.site_prefix}/#{path}"
        # Tracked before the call: a put that times out after S3 stored the object must still be cleaned up.
        written_keys << key
        s3.put_object(
          bucket: S3_BUCKET,
          key:,
          body: file,
          content_length: copied,
          content_type: ProductBuild.content_type_for(path),
        )
        copied
      end
    end

    # Copies one entry out of the archive and closes the stream it read it through: rubyzip opens one
    # IO per entry, so leaving them open would hold a descriptor per file in the build.
    def copy_entry_bytes(entry, file, remaining_bytes)
      stream = entry.get_input_stream
      begin
        IO.copy_stream(stream, file, remaining_bytes + 1)
      ensure
        stream.close
      end
    end

    # The single folder the zip wraps the whole site in, or nil when the site sits at its root.
    # `zip -r game.zip game/` is what a seller's own machine produces, so that one shape is
    # unpacked from the inside; a zip with more than one top-level entry has no single site to
    # play, and one whose single top-level name is a file is left to the index.html check.
    def folder_to_strip(paths)
      return nil if paths.include?("index.html")

      top_level = paths.map { |path| path.split("/").first }.uniq
      raise UnpackError, "The zip has more than one top-level entry, so there is no single site to play." if top_level.size > 1

      top_level.first if paths.all? { |path| path.start_with?("#{top_level.first}/") }
    end

    # The entry's checked name relative to the site prefix, once the folder the zip wraps it in is gone.
    def relative_entry_name(name, folder)
      path = folder ? name.delete_prefix("#{folder}/") : name
      if "#{build.site_prefix}/#{path}".bytesize > S3_KEY_MAX_BYTES
        raise UnpackError, "The zip has an entry with a name that is too long: #{shown(path)}."
      end

      path
    end

    # The entry's path relative to the site prefix, or an error when the entry tries to leave it.
    # A folder entry such as `./` names no folder once it is normalized; folders are never written, so
    # it is let through instead of being read as an entry outside the build.
    def normalize_entry_name(name, directory: false)
      # rubyzip hands names back as raw bytes whatever the archive's UTF-8 flag says, and S3 keys
      # must be UTF-8.
      name = name.to_s.dup.force_encoding(Encoding::UTF_8)
      raise UnpackError, "The zip has an entry with no name." if name.empty?
      raise UnpackError, "The zip has an entry whose name is not valid UTF-8: #{shown(name)}." unless name.valid_encoding?
      # Control characters cannot go into the XML body of the batched delete that cleans up a failed run;
      # backslashes are path separators on Windows.
      raise UnpackError, "The zip has an entry with an unsafe name: #{shown(name)}." if name.match?(/[\p{Cc}\u{FFFE}\u{FFFF}\\]/)
      raise UnpackError, "The zip has an absolute path: #{shown(name)}." if name.start_with?("/") || name.match?(/\A[A-Za-z]:/)

      segments = name.split("/").reject { _1.empty? || _1 == "." }
      return "" if segments.empty? && directory
      if segments.empty? || segments.any? { _1 == ".." }
        raise UnpackError, "The zip has an entry outside its own folder: #{shown(name)}."
      end

      segments.join("/")
    end

    def check_credential_page!(file, path)
      return unless ProductBuild::PAGE_EXTENSIONS.include?(File.extname(path).delete_prefix(".").downcase)
      return unless credential_check_applies?

      file.rewind
      page = file.read.force_encoding(Encoding::UTF_8).scrub
      return unless credential_page?(page)

      Rails.logger.info("[ProductBuildCredentialPage] #{{ build_id: build.id, product_id: build.product_id, seller_id: build.product.user_id, path: }.to_json}")
      raise UnpackError, CREDENTIAL_PAGE_HELD
    end

    def credential_page?(page)
      types = Nokogiri::HTML(page).css("input").map { _1["type"].to_s.strip.downcase }
      types.include?("password") || (types.include?("email") && page.match?(PHISHING_WORDS))
    end

    def credential_check_applies?
      return @credential_check_applies if defined?(@credential_check_applies)

      @credential_check_applies = ContentModeration::GumroadImpersonation.unproven_seller?(build.product.user)
    end

    def shown(name)
      name.to_s.dup.force_encoding(Encoding::UTF_8).scrub.gsub(/\p{Cc}/) { format("\\x%02X", _1.ord) }.truncate(ENTRY_NAME_MAX_LENGTH)
    end
end
