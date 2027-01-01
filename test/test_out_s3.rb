require 'fluent/test'
require 'fluent/test/helpers'
require 'fluent/test/log'
require 'fluent/test/driver/output'
require 'fluent/version'
require 'aws-sdk-s3'
require 'fluent/plugin/out_s3'
require 'fluent/plugin/s3_compressor_parquet'

require 'test/unit/rr'
require 'zlib'
require 'fileutils'
require 'timecop'
require 'ostruct'

include Fluent::Test::Helpers

class S3OutputTest < Test::Unit::TestCase
  def setup
#    Fluent::Test.setup
  end

  def teardown
    Dir.glob('test/tmp/*').each {|file| FileUtils.rm_f(file) }
  end

  CONFIG = %[
    aws_key_id test_key_id
    aws_sec_key test_sec_key
    s3_bucket test_bucket
    path log
    utc
    buffer_type memory
    time_slice_format %Y%m%d-%H
  ]

  def create_driver(conf = CONFIG)
    Fluent::Test::Driver::Output.new(Fluent::Plugin::S3Output) do
      def format(tag, time, record)
        super
      end

      def write(chunk)
        chunk.read
      end

      private

      def ensure_bucket
      end

      def check_apikeys
      end
    end.configure(conf)
  end

  sub_test_case "configure" do
    def test_configure
      d = create_driver
      assert_equal 'test_key_id', d.instance.aws_key_id
      assert_equal 'test_sec_key', d.instance.aws_sec_key
      assert_equal 'test_bucket', d.instance.s3_bucket
      assert_equal 'log', d.instance.path
      assert_equal 'gz', d.instance.instance_variable_get(:@compressor).ext
      assert_equal 'application/x-gzip', d.instance.instance_variable_get(:@compressor).content_type
      assert_equal false, d.instance.force_path_style
      assert_equal nil, d.instance.compute_checksums
      assert_equal nil, d.instance.signature_version
      assert_equal true, d.instance.check_bucket
      assert_equal true, d.instance.check_object
    end

    def test_aws_profile
      d = create_driver(%[
        aws_profile test_profile
        s3_bucket test_bucket
        path log
        utc
        buffer_type memory
        time_slice_format %Y%m%d-%H
      ])
      assert_equal 'test_profile', d.instance.aws_profile
    end

    def test_aws_credential_process
      d = create_driver(%[
        aws_credential_process "/path/to/aws_signing_helper credential-process"
        s3_bucket test_bucket
        path log
        utc
        buffer_type memory
        time_slice_format %Y%m%d-%H
      ])
      assert_equal '/path/to/aws_signing_helper credential-process', d.instance.aws_credential_process
    end

    def test_s3_endpoint_with_valid_endpoint
      d = create_driver(CONFIG + 's3_endpoint riak-cs.example.com')
      assert_equal 'riak-cs.example.com', d.instance.s3_endpoint
    end

    data('US West (Oregon)' => 's3-us-west-2.amazonaws.com',
         'EU (Frankfurt)' => 's3.eu-central-1.amazonaws.com',
         'Asia Pacific (Tokyo)' => 's3-ap-northeast-1.amazonaws.com')
    def test_s3_endpoint_with_invalid_endpoint(endpoint)
      assert_raise(Fluent::ConfigError, "s3_endpoint parameter is not supported, use s3_region instead. This parameter is for S3 compatible services") {
        create_driver(CONFIG + "s3_endpoint #{endpoint}")
      }
    end

    def test_configure_with_mime_type_json
      conf = CONFIG.clone
      conf << "\nstore_as json\n"
      d = create_driver(conf)
      assert_equal 'json', d.instance.instance_variable_get(:@compressor).ext
      assert_equal 'application/json', d.instance.instance_variable_get(:@compressor).content_type
    end

    def test_configure_with_mime_type_text
      conf = CONFIG.clone
      conf << "\nstore_as text\n"
      d = create_driver(conf)
      assert_equal 'txt', d.instance.instance_variable_get(:@compressor).ext
      assert_equal 'text/plain', d.instance.instance_variable_get(:@compressor).content_type
    end

    def test_configure_with_mime_type_lzo
      conf = CONFIG.clone
      conf << "\nstore_as lzo\n"
      d = create_driver(conf)
      assert_equal 'lzo', d.instance.instance_variable_get(:@compressor).ext
      assert_equal 'application/x-lzop', d.instance.instance_variable_get(:@compressor).content_type
    rescue => e
      # TODO: replace code with disable lzop command
      assert(e.is_a?(Fluent::ConfigError))
    end

    data('level default' => nil,
         'level 1' => 1)
    def test_configure_with_mime_type_zstd(level)
      conf = CONFIG.clone
      conf << "\nstore_as zstd\n"
      conf << "\n<compress>\nlevel #{level}\n</compress>\n" if level
      d = create_driver(conf)
      assert_equal 'zst', d.instance.instance_variable_get(:@compressor).ext
      assert_equal 'application/x-zst', d.instance.instance_variable_get(:@compressor).content_type
      assert_equal (level || 3), d.instance.instance_variable_get(:@compressor).instance_variable_get(:@compress_config).level
    end

    def test_configure_with_path_style
      conf = CONFIG.clone
      conf << "\nforce_path_style true\n"
      d = create_driver(conf)
      assert d.instance.force_path_style
    end

    def test_configure_with_compute_checksums
      conf = CONFIG.clone
      conf << "\ncompute_checksums false\n"
      d = create_driver(conf)
      assert_equal false, d.instance.compute_checksums
    end

    def test_configure_with_hex_random_length
      conf = CONFIG.clone
      assert_raise Fluent::ConfigError do
        create_driver(conf + "\nhex_random_length 17\n")
      end
      assert_nothing_raised do
        create_driver(conf + "\nhex_random_length 16\n")
      end
    end

    def test_configure_with_no_check_on_s3
      conf = CONFIG.clone
      conf << "\ncheck_bucket false\ncheck_object false\n"
      d = create_driver(conf)
      assert_equal false, d.instance.check_bucket
      assert_equal false, d.instance.check_object
    end

    def test_configure_with_grant
      conf = CONFIG.clone
      conf << "\grant_full_control id='0123456789'\ngrant_read id='1234567890'\ngrant_read_acp id='2345678901'\ngrant_write_acp id='3456789012'\n"
      d = create_driver(conf)
      assert_equal "id='0123456789'", d.instance.grant_full_control
      assert_equal "id='1234567890'", d.instance.grant_read
      assert_equal "id='2345678901'", d.instance.grant_read_acp
      assert_equal "id='3456789012'", d.instance.grant_write_acp
    end

    CONFIG_WITH_OBJECTKEY_DEFAULT = %[
      s3_object_key_format "%{path}%{time_slice}_%{index}.%{file_extension}"
      aws_key_id test_key_id
      aws_sec_key test_sec_key
      s3_bucket test_bucket
      path log
      utc
      buffer_type memory
      time_slice_format %Y%m%d-%H
    ]

    CONFIG_WITH_OBJECTKEY_FIXED_FOR_MULTI_THEAD = %[
      s3_object_key_format "%{path}%{time_slice}_${chunk_id}.%{file_extension}"
      aws_key_id test_key_id
      aws_sec_key test_sec_key
      s3_bucket test_bucket
      path log
      utc
      buffer_type memory
      time_slice_format %Y%m%d-%H
    ]

    data("non_objectkey", {"expected_warning_num" => 1, "conf" => CONFIG, "workers" => 1, "with_multi_buffers" => false})
    data("non_objectkey-multi_buffer", {"expected_warning_num" => 2, "conf" => CONFIG, "workers" => 1, "with_multi_buffers" => true})
    data("non_objectkey-multi_worker", {"expected_warning_num" => 2, "conf" => CONFIG, "workers" => 2, "with_multi_buffers" => false})
    data("default_objectkey", {"expected_warning_num" => 0, "conf" => CONFIG_WITH_OBJECTKEY_DEFAULT, "workers" => 1, "with_multi_buffers" => false})
    data("default_objectkey-multi_buffer", {"expected_warning_num" => 1, "conf" => CONFIG_WITH_OBJECTKEY_DEFAULT, "workers" => 1, "with_multi_buffers" => true})
    data("default_objectkey-multi_worker", {"expected_warning_num" => 1, "conf" => CONFIG_WITH_OBJECTKEY_DEFAULT, "workers" => 2, "with_multi_buffers" => false})
    data("fixed_objectkey", {"expected_warning_num" => 0, "conf" => CONFIG_WITH_OBJECTKEY_FIXED_FOR_MULTI_THEAD, "workers" => 1, "with_multi_buffers" => false})
    data("fixed_objectkey-multi_buffer", {"expected_warning_num" => 0, "conf" => CONFIG_WITH_OBJECTKEY_FIXED_FOR_MULTI_THEAD, "workers" => 1, "with_multi_buffers" => true})
    data("fixed_objectkey-multi_worker", {"expected_warning_num" => 0, "conf" => CONFIG_WITH_OBJECTKEY_FIXED_FOR_MULTI_THEAD, "workers" => 2, "with_multi_buffers" => false})
    def test_configure_warning_on_parallel(data)
      conf = data["conf"].clone
      if data["with_multi_buffers"]
        conf << "\n<buffer>\n@type memory\nflush_thread_count 2\n</buffer>\n"
      end
      assert_rr do
        d = Fluent::Test::Driver::Output.new(Fluent::Plugin::S3Output, opts: {"workers": data["workers"]})
        mock(d.instance.log).warn(anything).times(data["expected_warning_num"])
        d.configure(conf)
      end
    end
  end

  def test_format
    d = create_driver

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, { "a" => 1 })
      d.feed(time, { "a" => 2 })
    end
    expected = [
      %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n],
      %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n]
    ]
    assert_equal(expected, d.formatted)
  end

  def test_format_included_tag_and_time
    config = [CONFIG, 'include_tag_key true', 'include_time_key true'].join("\n")
    d = create_driver(config)

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, { "a" => 1 })
      d.feed(time, { "a" => 2 })
    end
    expected = [
      %[2011-01-02T13:14:15Z\ttest\t{"a":1,"tag":"test","time":"2011-01-02T13:14:15Z"}\n],
      %[2011-01-02T13:14:15Z\ttest\t{"a":2,"tag":"test","time":"2011-01-02T13:14:15Z"}\n]
    ]
    assert_equal(expected, d.formatted)
  end

  def test_format_with_format_ltsv
    config = [CONFIG, 'format ltsv'].join("\n")
    d = create_driver(config)

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1, "b"=>1})
      d.feed(time, {"a"=>2, "b"=>2})
    end
    expected = [
      %[a:1\tb:1\n],
      %[a:2\tb:2\n]
    ]
    assert_equal(expected, d.formatted)
  end

  def test_format_with_format_json
    config = [CONFIG, 'format json'].join("\n")
    d = create_driver(config)

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end
    expected = [
      %[{"a":1}\n],
      %[{"a":2}\n]
    ]
    assert_equal(expected, d.formatted)
  end

  def test_format_with_format_json_included_tag
    config = [CONFIG, 'format json', 'include_tag_key true'].join("\n")
    d = create_driver(config)

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end
    expected = [
      %[{"a":1,"tag":"test"}\n],
      %[{"a":2,"tag":"test"}\n]
    ]
    assert_equal(expected, d.formatted)
  end

  def test_format_with_format_json_included_time
    config = [CONFIG, 'format json', 'include_time_key true'].join("\n")
    d = create_driver(config)

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end
    expected = [
      %[{"a":1,"time":"2011-01-02T13:14:15Z"}\n],
      %[{"a":2,"time":"2011-01-02T13:14:15Z"}\n]
    ]
    assert_equal(expected, d.formatted)
  end

  def test_format_with_format_json_included_tag_and_time
    config = [CONFIG, 'format json', 'include_tag_key true', 'include_time_key true'].join("\n")
    d = create_driver(config)

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end
    expected = [
      %[{"a":1,"tag":"test","time":"2011-01-02T13:14:15Z"}\n],
      %[{"a":2,"tag":"test","time":"2011-01-02T13:14:15Z"}\n]
    ]
    assert_equal(expected, d.formatted)
  end

  CONFIG_TIME_SLICE = <<EOC
    aws_key_id test_key_id
    aws_sec_key test_sec_key
    s3_bucket test_bucket
    s3_object_key_format %{path}/events/ts=%{time_slice}/events_%{index}-%{hostname}.%{file_extension}
    time_slice_format %Y%m%d-%H
    path log
    utc
    buffer_type memory
    @log_level debug
    check_bucket true
    check_object true
EOC

  def create_time_sliced_driver(conf = CONFIG_TIME_SLICE)
    Fluent::Test::Driver::Output.new(Fluent::Plugin::S3Output) do
      def format(tag, time, record)
        super
      end

      def write(chunk)
        super
      end

      private

      def check_apikeys
      end
    end.configure(conf)
  end

  def test_write_with_hardened_s3_policy
    # Partial mock the S3Bucket, not to make an actual connection to Amazon S3
    setup_mocks_hardened_policy
    s3_local_file_path = "/tmp/s3-test.txt"
    # @s3_object_key_format will be hard_coded with timestamp only,
    # as in this case, it will not check for object existence, not even bucker existence
    # check_bukcet and check_object both of this config parameter should be false
    # @s3_object_key_format = "%{path}/%{time_slice}_%{hms_slice}.%{file_extension}"
    setup_s3_object_mocks_hardened_policy()

    # We must use TimeSlicedOutputTestDriver instead of BufferedOutputTestDriver,
    # to make assertions on chunks' keys
    config = CONFIG_TIME_SLICE.gsub(/check_object true/, "check_object false\n")
    config = config.gsub(/check_bucket true/, "check_bucket false\n")
    d = create_time_sliced_driver(config)

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end

    Zlib::GzipReader.open(s3_local_file_path) do |gz|
      data = gz.read
      assert_equal %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                   %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n],
                   data
    end
    FileUtils.rm_f(s3_local_file_path)
  end

  def test_write_with_custom_s3_object_key_format
    # Partial mock the S3Bucket, not to make an actual connection to Amazon S3
    setup_mocks(true)
    s3_local_file_path = "/tmp/s3-test.txt"
    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path)

    d = create_time_sliced_driver

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end

    Zlib::GzipReader.open(s3_local_file_path) do |gz|
      data = gz.read
      assert_equal %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                   %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n],
                   data
    end
    FileUtils.rm_f(s3_local_file_path)
  end

  def test_write_with_custom_s3_object_key_format_containing_uuid_flush_placeholder

    # Partial mock the S3Bucket, not to make an actual connection to Amazon S3
    setup_mocks(true)

    uuid = "5755e23f-9b54-42d8-8818-2ea38c6f279e"
    stub(::SecureRandom).uuid{ uuid }

    s3_local_file_path = "/tmp/s3-test.txt"
    s3path = "log/events/ts=20110102-13/events_0-#{uuid}.gz"
    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path, s3path: s3path)

    config = CONFIG_TIME_SLICE.gsub(/%{hostname}/,"%{uuid_flush}")
    d = create_time_sliced_driver(config)

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end

    Zlib::GzipReader.open(s3_local_file_path) do |gz|
      data = gz.read
      assert_equal %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                   %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n],
                   data
    end
    FileUtils.rm_f(s3_local_file_path)
    Dir.glob('tmp/*').each {|file| FileUtils.rm_f(file) }
  end

  # ToDo: need to test hex_random does not change on retry, but it is difficult with
  # the current fluentd test helper because it does not provide a way to run with the same chunks
  def test_write_with_custom_s3_object_key_format_containing_hex_random_placeholder
    unique_hex = "5226c3c4fb3d49b15226c3c4fb3d49b1"
    hex_random = unique_hex.reverse[0...5]

    config = CONFIG_TIME_SLICE.gsub(/%{hostname}/,"%{hex_random}") << "\nhex_random_length #{hex_random.length}"
    config = config.gsub(/buffer_type memory/, "buffer_type file\nbuffer_path test/tmp/buf")

    # Partial mock the S3Bucket, not to make an actual connection to Amazon S3
    setup_mocks(true)

    s3path = "log/events/ts=20110102-13/events_0-#{hex_random}.gz"
    s3_local_file_path = "/tmp/s3-test.txt"
    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path, s3path: s3path)

    d = create_time_sliced_driver(config)
    stub(Fluent::UniqueId).hex(anything) { unique_hex }

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end

    Zlib::GzipReader.open(s3_local_file_path) do |gz|
      data = gz.read
      assert_equal %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                   %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n],
                   data
    end
    FileUtils.rm_f(s3_local_file_path)
  end

  def test_write_with_zstd
    setup_mocks(true)
    s3_local_file_path = "/tmp/s3-test.zst"

    expected_s3path = "log/events/ts=20110102-13/events_0-#{Socket.gethostname}.zst"

    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path, s3path: expected_s3path)

    config = CONFIG_TIME_SLICE + "\nstore_as zstd\n"
    d = create_time_sliced_driver(config)

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, { "a" => 1 })
      d.feed(time, { "a" => 2 })
    end

    File.open(s3_local_file_path, 'rb') do |file|
      compressed_data = file.read
      uncompressed_data = Zstd.decompress(compressed_data)
      expected_data = %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                      %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n]
      assert_equal expected_data, uncompressed_data
    end
    FileUtils.rm_f(s3_local_file_path)
  end

  def test_no_compress_by_gzip_with_compressed_buffer
    setup_mocks(true)
    s3_local_file_path = "/tmp/s3-test.gz"
    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path)

    d = create_time_sliced_driver(CONFIG_TIME_SLICE + <<~EOF)
      <buffer tag,time>
        @type memory
        compress gzip
        timekey 3600
        timekey_use_utc true
      </buffer>
    EOF

    # GzipCompressor should not use Zlib::GzipWriter
    dont_allow(Zlib::GzipWriter).new

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end

    data = ""
    File.open(s3_local_file_path, "rb") do |f|
      until f.eof?
        gz = Zlib::GzipReader.new(f)
        data << gz.read

        unused = gz.unused
        gz.finish
        f.pos -= unused.length if unused
      end
    end
    assert_equal %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                 %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n],
                 data
    FileUtils.rm_f(s3_local_file_path)
  end

  def test_no_compress_by_gzip_command_with_compressed_buffer
    setup_mocks(true)
    s3_local_file_path = "/tmp/s3-test.gz"
    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path)

    d = create_time_sliced_driver(CONFIG_TIME_SLICE + <<~EOF)
      store_as gzip_command
      <buffer tag,time>
        @type memory
        compress gzip
        timekey 3600
        timekey_use_utc true
      </buffer>
    EOF

    # GzipCommandCompressor should not use Kernel.system and Zlib::GzipWriter
    dont_allow(Kernel).system
    dont_allow(Zlib::GzipWriter).new

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end

    data = ""
    File.open(s3_local_file_path, "rb") do |f|
      until f.eof?
        gz = Zlib::GzipReader.new(f)
        data << gz.read

        unused = gz.unused
        gz.finish
        f.pos -= unused.length if unused
      end
    end
    assert_equal %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                 %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n],
                 data
    FileUtils.rm_f(s3_local_file_path)
  end

  def test_no_compress_by_zstd_with_compressed_buffer
    pend "This test require Fluentd 1.19.0 or later which supports zstd buffer compressed." if Gem::Version.new(Fluent::VERSION) < Gem::Version.new('1.19.0')

    setup_mocks(true)
    s3_local_file_path = "/tmp/s3-test.zst"
    expected_s3path = "log/events/ts=20110102-13/events_0-#{Socket.gethostname}.zst"
    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path, s3path: expected_s3path)

    d = create_time_sliced_driver(CONFIG_TIME_SLICE + <<~EOF)
      store_as zstd
      <buffer tag,time>
        @type memory
        compress zstd
        timekey 3600
        timekey_use_utc true
      </buffer>
    EOF

    # ZstdCompressor should not use Zstd.compress
    dont_allow(Zstd).compress

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end

    File.open(s3_local_file_path, 'rb') do |file|
      compressed_data = file.read
      uncompressed_data = Zstd.decompress(compressed_data)
      expected_data = %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                      %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n]
      assert_equal expected_data, uncompressed_data
    end
    FileUtils.rm_f(s3_local_file_path)
  end

  data("gzip" => :gzip, "zstd" => :zstd)
  def test_compress_by_gzip_command_with_compressed_file_buffer(buffer_compress)
    pend "This test require Fluentd 1.19.0 or later which supports zstd buffer compressed." if buffer_compress == :zstd && Gem::Version.new(Fluent::VERSION) < Gem::Version.new('1.19.0')

    setup_mocks(true)
    s3_local_file_path = "/tmp/s3-test.gz"
    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path)
    stub.proxy(Tempfile).new("chunk-gzip-tmp")
    buffer_path = Dir.mktmpdir

    d = create_time_sliced_driver(CONFIG_TIME_SLICE + <<~EOF)
      store_as gzip_command
      <buffer tag,time>
        @type file
        path #{buffer_path}
        compress #{buffer_compress}
        timekey 3600
        timekey_use_utc true
      </buffer>
    EOF

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end

    data = ""
    File.open(s3_local_file_path, "rb") do |f|
      until f.eof?
        gz = Zlib::GzipReader.new(f)
        data << gz.read

        unused = gz.unused
        gz.finish
        f.pos -= unused.length if unused
      end
    end
    assert_equal %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                 %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n],
                 data
  ensure
    FileUtils.rm_f(s3_local_file_path) if s3_local_file_path
    FileUtils.rm_rf(buffer_path) if buffer_path
  end

  def test_compress_by_gzip_command_fallback_to_gzip_writer
    setup_mocks(true)
    s3_local_file_path = "/tmp/s3-test.gz"
    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path)
    stub.proxy(Tempfile).new("chunk-gzip-tmp")

    d = create_time_sliced_driver(CONFIG_TIME_SLICE + "store_as gzip_command\n")

    # Make the gzip command fail
    any_instance_of(Fluent::Plugin::S3Output::GzipCommandCompressor) do |klass|
      stub(klass).system { false }
    end

    d.instance.log.out.flush_logs = false
    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end
    logs = d.instance.log.out.logs
    assert_true logs.any? {|log| log.include?('Fallback to GzipWriter') }
    assert_false logs.any? {|log| log.include?('failed to flush the buffer') }

    Zlib::GzipReader.open(s3_local_file_path) do |gz|
      assert_equal %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                   %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n],
                   gz.read
    end
  ensure
    if d
      d.instance.log.out.flush_logs = true
      d.instance.log.out.reset
    end
    FileUtils.rm_f(s3_local_file_path) if s3_local_file_path
  end

  data("lzma2" => ["lzma2", "xz"], "lzo" => ["lzo", "lzop"])
  def test_retry_without_upload_when_command_fails(data)
    store_as, command = data
    config = CONFIG_TIME_SLICE.gsub(/check_object true/, "check_object false\n")
    config = config.gsub(/check_bucket true/, "check_bucket false\n")

    client = Aws::S3::Client.new(stub_responses: true, region: "us-east-1")
    stub(Aws::S3::Client).new(anything) { client }

    # xz and lzop may not be installed. Make the command fail only the first time
    results = [false, true]
    uploads_before_command = []
    any_instance_of(Fluent::Plugin::S3Output::COMPRESSOR_REGISTRY.lookup(store_as)) do |klass|
      stub(klass).check_command
      stub(klass).system do
        uploads_before_command << client.api_requests.size
        results.shift
      end
    end

    d = create_time_sliced_driver(config + "store_as #{store_as}\n")

    d.instance.log.out.flush_logs = false
    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test", force_flush_retry: true) do
      d.feed(time, {"a"=>1})
    end
    logs = d.instance.log.out.logs

    assert_equal [0, 0], uploads_before_command
    assert_equal [:put_object], client.api_requests.map {|req| req[:operation_name] }
    assert_true logs.any? {|log| log.include?("failed to flush the buffer") && log.include?("failed to execute #{command} command") }
  ensure
    if d
      d.instance.log.out.flush_logs = true
      d.instance.log.out.reset
    end
  end

  # With -o, lzop copies the time and the mode of the input file. If this fails,
  # it exits with 2 although the output file is correct
  FAKE_LZOP = <<'EOC'
#!/bin/sh
output=
stdout=
while [ $# -gt 0 ]; do
  case "$1" in
    -o) output=$2; shift ;;
    -c) stdout=1 ;;
    -*) ;;
    *) input=$1 ;;
  esac
  shift
done
if [ -n "$output" ]; then
  { echo "fake lzo"; cat "$input"; } > "$output"
  exit 2
fi
if [ -n "$stdout" ]; then
  echo "fake lzo"
  cat "$input"
fi
EOC

  def test_write_with_lzop_which_cannot_copy_time_and_mode
    omit "The fake lzop is a shell script" if Fluent.windows?

    original_path = ENV["PATH"]
    bin_dir = Dir.mktmpdir
    File.write(File.join(bin_dir, "lzop"), FAKE_LZOP)
    File.chmod(0755, File.join(bin_dir, "lzop"))
    ENV["PATH"] = [bin_dir, original_path].join(File::PATH_SEPARATOR)

    # The temporary file is removed after the upload, so read it during the upload
    bodies = []
    client = Aws::S3::Client.new(stub_responses: true, region: "us-east-1")
    client.stub_responses(:put_object, ->(context) {
      bodies << context.params[:body].read
      {}
    })
    stub(Aws::S3::Client).new(anything) { client }

    config = CONFIG_TIME_SLICE.gsub(/check_object true/, "check_object false\n")
    config = config.gsub(/check_bucket true/, "check_bucket false\n")
    d = create_time_sliced_driver(config + "store_as lzo\n")
    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
    end

    assert_equal [%[fake lzo\n2011-01-02T13:14:15Z\ttest\t{"a":1}\n]], bodies
  ensure
    ENV["PATH"] = original_path if original_path
    FileUtils.rm_rf(bin_dir) if bin_dir
  end

  # It fails when the path of the input file is split into several arguments
  FAKE_COMPRESS_COMMAND = <<'EOC'
#!/bin/sh
[ "$#" -eq 3 ] || exit 1
echo "$1 $2"
cat "$3"
EOC

  data(
    "gzip_command with a memory buffer" => ["gzip_command", "gzip", "memory"],
    "gzip_command with a file buffer" => ["gzip_command", "gzip", "file"],
    "lzma2" => ["lzma2", "xz", "memory"],
    "lzo" => ["lzo", "lzop", "memory"]
  )
  def test_compress_with_command_when_path_has_special_characters(data)
    omit "The fake command is a shell script" if Fluent.windows?

    store_as, command, buffer_type = data
    original_path = ENV["PATH"]
    original_tmpdir = ENV["TMPDIR"]
    root_dir = Dir.mktmpdir
    bin_dir = File.join(root_dir, "bin")
    tmp_dir = File.join(root_dir, %q[it's a "tmp" $dir])
    FileUtils.mkdir([bin_dir, tmp_dir])
    File.write(File.join(bin_dir, command), FAKE_COMPRESS_COMMAND)
    File.chmod(0755, File.join(bin_dir, command))
    ENV["PATH"] = [bin_dir, original_path].join(File::PATH_SEPARATOR)
    ENV["TMPDIR"] = tmp_dir

    # The temporary file is removed after the upload, so read it during the upload
    bodies = []
    client = Aws::S3::Client.new(stub_responses: true, region: "us-east-1")
    client.stub_responses(:put_object, ->(context) {
      bodies << context.params[:body].read
      {}
    })
    stub(Aws::S3::Client).new(anything) { client }

    config = CONFIG_TIME_SLICE.gsub(/check_object true/, "check_object false\n")
    config = config.gsub(/check_bucket true/, "check_bucket false\n")
    config = config.gsub(/buffer_type memory/, "")
    # The shell still has to expand command_parameter
    d = create_time_sliced_driver(config + <<~EOF)
      store_as #{store_as}
      command_parameter -$((4 + 5))
      <buffer tag,time>
        @type #{buffer_type}
        #{"path #{tmp_dir}/buffer" if buffer_type == "file"}
        timekey 3600
        timekey_use_utc true
      </buffer>
    EOF
    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
    end

    assert_equal [%[-9 -c\n2011-01-02T13:14:15Z\ttest\t{"a":1}\n]], bodies
  ensure
    ENV["PATH"] = original_path if original_path
    ENV["TMPDIR"] = original_tmpdir if original_path
    FileUtils.rm_rf(root_dir) if root_dir
  end

  def test_escape_path_with_invalid_bytes
    omit "Only double quotes are added on Windows" if Fluent.windows?

    escaped = Fluent::Plugin::S3Output::Compressor.new(log: nil).__send__(:escape_path, "/tmp/a\xFF b")

    # command_parameter can have non-ASCII characters
    assert_equal("xz \u3042 /tmp/a\\\xFF\\ b", "xz \u3042 #{escaped}")
  end

  data("gzip" => :gzip, "zstd" => :zstd)
  def test_compress_by_parquet_with_compressed_file_buffer(buffer_compress)
    pend "This test require Fluentd 1.19.0 or later which supports zstd buffer compressed." if buffer_compress == :zstd && Gem::Version.new(Fluent::VERSION) < Gem::Version.new('1.19.0')

    setup_mocks(true)
    s3obj = stub(Aws::S3::Object.new(bucket_name: "test_bucket", key: "test", client: @s3_client))
    s3obj.exists? { false }
    s3obj.put(anything)
    @s3_bucket.object("log/events/ts=20110102-13/events_0-#{Socket.gethostname}.parquet") { s3obj }

    # columnify is not installed in CI, so record what it would read
    columnify_input = nil
    status = Object.new
    def status.success?; true; end
    any_instance_of(Fluent::Plugin::S3Output::ParquetCompressor) do |klass|
      stub(klass).check_command
      stub(klass).columnify do |src_path, _dst_path|
        columnify_input = File.binread(src_path)
        ["", "", status]
      end
    end
    buffer_path = Dir.mktmpdir

    d = create_time_sliced_driver(CONFIG_TIME_SLICE + <<~EOF)
      store_as parquet
      <compress>
        schema_type avro
        schema_file /dev/null
        record_type jsonl
      </compress>
      <format>
        @type json
      </format>
      <buffer tag,time>
        @type file
        path #{buffer_path}
        compress #{buffer_compress}
        timekey 3600
        timekey_use_utc true
      </buffer>
    EOF

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end

    assert_equal %[{"a":1}\n{"a":2}\n], columnify_input
  ensure
    FileUtils.rm_rf(buffer_path) if buffer_path
  end

  def test_write_uploads_object_to_s3
    d = create_time_sliced_driver

    uploaded = nil
    client = Aws::S3::Client.new(stub_responses: true, region: "us-east-1")
    client.stub_responses(:head_object, { status_code: 404, headers: {}, body: "" })
    client.stub_responses(:put_object, lambda { |context|
      body = context.params[:body]
      uploaded = body.respond_to?(:read) ? body.read : body.to_s
      {}
    })
    stub(Aws::S3::Client).new(anything).at_least(0) { client }

    time = event_time("2011-01-02 13:14:15 UTC")
    d.run(default_tag: "test") do
      d.feed(time, {"a"=>1})
      d.feed(time, {"a"=>2})
    end

    put_requests = client.api_requests.select { |req| req[:operation_name] == :put_object }
    assert_equal 1, put_requests.size, "expected exactly one put_object request"
    put = put_requests.first
    assert_equal "test_bucket", put[:params][:bucket]
    assert_equal "log/events/ts=20110102-13/events_0-#{Socket.gethostname}.gz", put[:params][:key]
    assert_not_nil uploaded, "expected the object body to be read during put_object"
    assert_equal %[2011-01-02T13:14:15Z\ttest\t{"a":1}\n] +
                 %[2011-01-02T13:14:15Z\ttest\t{"a":2}\n],
                 Zlib::GzipReader.zcat(StringIO.new(uploaded))
  end

  class MockResponse
    attr_reader :data

    def initialize(data)
      @data = data
    end
  end

  def setup_mocks(exists_return = false)
    @s3_client = stub(Aws::S3::Client.new(stub_responses: true))
    stub(@s3_client).config { OpenStruct.new({region: "us-east-1"}) }
    # aws-sdk-s3 calls Client#put_object inside Object#put
    mock(@s3_client).put_object(anything).at_least(0) { MockResponse.new({}) }
    mock(Aws::S3::Client).new(anything).at_least(0) { @s3_client }
    @s3_resource = mock(Aws::S3::Resource.new(client: @s3_client))
    mock(Aws::S3::Resource).new(client: @s3_client) { @s3_resource }
    @s3_bucket = mock(Aws::S3::Bucket.new(name: "test",
                                          client: @s3_client))
    @s3_bucket.exists? { exists_return }
    @s3_object = mock(Aws::S3::Object.new(bucket_name: "test_bucket",
                                          key: "test",
                                          client: @s3_client))
    @s3_object.exists?.at_least(0) { false }
    @s3_bucket.object(anything).at_least(0) { @s3_object }
    @s3_resource.bucket(anything) { @s3_bucket }
  end

  def setup_s3_object_mocks(params = {})
    s3path = params[:s3path] || "log/events/ts=20110102-13/events_0-#{Socket.gethostname}.gz"
    s3_local_file_path = params[:s3_local_file_path] || "/tmp/s3-test.txt"

    # Assert content of event logs which are being sent to S3
    s3obj = stub(Aws::S3::Object.new(bucket_name: "test_bucket",
                                     key: "test",
                                     client: @s3_client))
    s3obj.exists? { false }

    tempfile = File.new(s3_local_file_path, "w")
    stub(Tempfile).new("s3-") { tempfile }
    s3obj.put(body: tempfile,
              content_type: "application/x-gzip",
              storage_class: "STANDARD")

    @s3_bucket.object(s3path) { s3obj }
  end

  def setup_mocks_hardened_policy()
    @s3_client = stub(Aws::S3::Client.new(:stub_responses => true))
    stub(@s3_client).config { OpenStruct.new({region: "us-east-1"}) }
    mock(@s3_client).put_object(anything).at_least(0) { MockResponse.new({}) }
    mock(Aws::S3::Client).new(anything).at_least(0) { @s3_client }
    @s3_resource = mock(Aws::S3::Resource.new(:client => @s3_client))
    mock(Aws::S3::Resource).new(:client => @s3_client) { @s3_resource }
    @s3_bucket = mock(Aws::S3::Bucket.new(:name => "test",
                                          :client => @s3_client))
    @s3_object = mock(Aws::S3::Object.new(:bucket_name => "test_bucket",
                                          :key => "test",
                                          :client => @s3_client))
    @s3_bucket.object(anything).at_least(0) { @s3_object }
    @s3_resource.bucket(anything) { @s3_bucket }
  end

  def setup_s3_object_mocks_hardened_policy(params = {})
    s3_local_file_path = params[:s3_local_file_path] || "/tmp/s3-test.txt"

    # Assert content of event logs which are being sent to S3
    s3obj = stub(Aws::S3::Object.new(:bucket_name => "test_bucket",
                                     :key => "test",
                                     :client => @s3_client))

    tempfile = File.new(s3_local_file_path, "w")
    stub(Tempfile).new("s3-") { tempfile }
    s3obj.put(:body => tempfile,
              :content_type => "application/x-gzip",
              :storage_class => "STANDARD")
  end

  def test_auto_create_bucket_false_with_non_existence_bucket
    setup_mocks

    config = CONFIG_TIME_SLICE + 'auto_create_bucket false'
    d = create_time_sliced_driver(config)
    assert_raise(RuntimeError, "The specified bucket does not exist: bucket = test_bucket") {
      d.run {}
    }
  end

  def test_auto_create_bucket_true_with_non_existence_bucket
    setup_mocks
    @s3_resource.create_bucket(bucket: "test_bucket")

    config = CONFIG_TIME_SLICE + 'auto_create_bucket true'
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
  end

  def test_credentials
    d = create_time_sliced_driver
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_instance_of(Aws::Credentials, credentials)
  end

  def test_assume_role_credentials
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    mock(Aws::AssumeRoleCredentials).new({ role_arn: "test_arn",
                                           role_session_name: "test_session",
                                           client: anything }){
      expected_credentials
    }
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      <assume_role_credentials>
        role_arn test_arn
        role_session_name test_session
      </assume_role_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_assume_role_credentials_with_region
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    sts_client = Aws::STS::Client.new(region: 'ap-northeast-1')
    mock(Aws::STS::Client).new(region: 'ap-northeast-1'){ sts_client }
    mock(Aws::AssumeRoleCredentials).new({ role_arn: "test_arn",
                                           role_session_name: "test_session",
                                           client: sts_client }){
      expected_credentials
    }
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      s3_region ap-northeast-1
      <assume_role_credentials>
        role_arn test_arn
        role_session_name test_session
      </assume_role_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_assume_role_with_iam_credentials
    expected_credentials = Aws::Credentials.new("test_key_id", "test_sec_key")
    sts_client = Aws::STS::Client.new(region: 'ap-northeast-1', credentials: expected_credentials)
    mock(Aws::Credentials).new("test_key_id", "test_sec_key") { expected_credentials }
    mock(Aws::STS::Client).new(region: 'ap-northeast-1', credentials: expected_credentials){ sts_client }
    mock(Aws::AssumeRoleCredentials).new({ role_arn: "test_arn",
                                           role_session_name: "test_session",
                                           client: sts_client } ){
      expected_credentials
    }
    config = CONFIG_TIME_SLICE
    config += %[
      s3_region ap-northeast-1

      <assume_role_credentials>
        role_arn test_arn
        role_session_name test_session
      </assume_role_credentials>
    ]
    # Use create_driver because it sends no request to S3. When aws-sdk-core 3.276.0 or later
    # signs a request, it calls Aws::Credentials.new, and the mock above rejects the call.
    d = create_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_assume_role_credentials_with_region_and_sts_http_proxy
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    expected_region = "ap-northeast-1"
    expected_sts_http_proxy = 'http://example.com'
    sts_client = Aws::STS::Client.new(region: expected_region, http_proxy: expected_sts_http_proxy)
    mock(Aws::STS::Client).new(region:expected_region, http_proxy: expected_sts_http_proxy){ sts_client }
    mock(Aws::AssumeRoleCredentials).new({ role_arn: "test_arn",
                                           role_session_name: "test_session",
                                           client: sts_client,
                                           sts_http_proxy: expected_sts_http_proxy }){
      expected_credentials
    }
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      s3_region #{expected_region}
      <assume_role_credentials>
        role_arn test_arn
        role_session_name test_session
        sts_http_proxy #{expected_sts_http_proxy}
      </assume_role_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_assume_role_credentials_with_sts_http_proxy
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    expected_sts_http_proxy = 'http://example.com'
    sts_client = Aws::STS::Client.new(region: "us-east-1", http_proxy: expected_sts_http_proxy)
    mock(Aws::STS::Client).new(region: "us-east-1", http_proxy: expected_sts_http_proxy){ sts_client }
    mock(Aws::AssumeRoleCredentials).new({ role_arn: "test_arn",
                                           role_session_name: "test_session",
                                           client: sts_client,
                                           sts_http_proxy: expected_sts_http_proxy }){
      expected_credentials
    }
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      <assume_role_credentials>
        role_arn test_arn
        role_session_name test_session
        sts_http_proxy #{expected_sts_http_proxy}
      </assume_role_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_assume_role_credentials_with_sts_endpoint_url
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    expected_sts_endpoint_url = 'http://example.com'
    sts_client = Aws::STS::Client.new(region: "us-east-1", endpoint: expected_sts_endpoint_url)
    mock(Aws::STS::Client).new(region: "us-east-1", endpoint: expected_sts_endpoint_url){ sts_client }
    mock(Aws::AssumeRoleCredentials).new({ role_arn: "test_arn",
                                           role_session_name: "test_session",
                                           client: sts_client,
                                           sts_endpoint_url: expected_sts_endpoint_url }){
      expected_credentials
    }
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      <assume_role_credentials>
        role_arn test_arn
        role_session_name test_session
        sts_endpoint_url #{expected_sts_endpoint_url}
      </assume_role_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_assume_role_credentials_with_sts_region
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    expected_sts_region = 'ap-south-1'
    sts_client = Aws::STS::Client.new(region: expected_sts_region)
    mock(Aws::STS::Client).new(region: expected_sts_region){ sts_client }
    mock(Aws::AssumeRoleCredentials).new({ role_arn: "test_arn",
                                           role_session_name: "test_session",
                                           client: sts_client }){
      expected_credentials
    }
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      <assume_role_credentials>
        role_arn test_arn
        role_session_name test_session
        sts_region #{expected_sts_region}
      </assume_role_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_web_identity_credentials
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    mock(Aws::AssumeRoleWebIdentityCredentials).new(
      {
        role_arn: "test_arn",
        role_session_name: "test_session",
        web_identity_token_file: "test_file",
        client: anything
      }
    ){
      expected_credentials
    }

    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      <web_identity_credentials>
        role_arn test_arn
        role_session_name test_session
        web_identity_token_file test_file
      </web_identity_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_web_identity_credentials_with_region_and_sts_http_proxy
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    expected_region = "ap-northeast-1"
    expected_sts_http_proxy = 'http://example.com'
    sts_client = Aws::STS::Client.new(region: expected_region, http_proxy: expected_sts_http_proxy)
    mock(Aws::STS::Client).new(region:expected_region, http_proxy: expected_sts_http_proxy){ sts_client }
    mock(Aws::AssumeRoleWebIdentityCredentials).new({ role_arn: "test_arn",
                                           role_session_name: "test_session",
                                           web_identity_token_file: "test_file",
                                           client: sts_client,
                                           sts_http_proxy: expected_sts_http_proxy }){
      expected_credentials
    }
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      s3_region #{expected_region}
      <web_identity_credentials>
        role_arn test_arn
        role_session_name test_session
        web_identity_token_file test_file
        sts_http_proxy #{expected_sts_http_proxy}
      </web_identity_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_web_identity_credentials_with_sts_http_proxy
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    expected_sts_http_proxy = 'http://example.com'
    sts_client = Aws::STS::Client.new(region: "us-east-1", http_proxy: expected_sts_http_proxy)
    mock(Aws::STS::Client).new(region: "us-east-1", http_proxy: expected_sts_http_proxy){ sts_client }
    mock(Aws::AssumeRoleWebIdentityCredentials).new({ role_arn: "test_arn",
                                           role_session_name: "test_session",
                                           web_identity_token_file: "test_file",
                                           client: sts_client,
                                           sts_http_proxy: expected_sts_http_proxy }){
      expected_credentials
    }
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      <web_identity_credentials>
        role_arn test_arn
        role_session_name test_session
        web_identity_token_file test_file
        sts_http_proxy #{expected_sts_http_proxy}
      </web_identity_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_web_identity_credentials_with_sts_endpoint_url
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    expected_sts_endpoint_url = 'http://example.com'
    sts_client = Aws::STS::Client.new(region: "us-east-1", endpoint: expected_sts_endpoint_url)
    mock(Aws::STS::Client).new(region: "us-east-1", endpoint: expected_sts_endpoint_url){ sts_client }
    mock(Aws::AssumeRoleWebIdentityCredentials).new({ role_arn: "test_arn",
                                           role_session_name: "test_session",
                                           web_identity_token_file: "test_file",
                                           client: sts_client,
                                           sts_endpoint_url: expected_sts_endpoint_url }){
      expected_credentials
    }
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      <web_identity_credentials>
        role_arn test_arn
        role_session_name test_session
        web_identity_token_file test_file
        sts_endpoint_url #{expected_sts_endpoint_url}
      </web_identity_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_web_identity_credentials_with_sts_region
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    sts_client = Aws::STS::Client.new(region: 'us-east-1')
    mock(Aws::STS::Client).new(region: 'us-east-1'){ sts_client }
    mock(Aws::AssumeRoleWebIdentityCredentials).new(
      {
        role_arn: "test_arn",
        role_session_name: "test_session",
        web_identity_token_file: "test_file",
        client: sts_client
      }
    ){
      expected_credentials
    }

    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      s3_region us-west-2
      <web_identity_credentials>
        role_arn test_arn
        role_session_name test_session
        web_identity_token_file test_file
        sts_region us-east-1
      </web_identity_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_instance_profile_credentials
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    mock(Aws::InstanceProfileCredentials).new({}).returns(expected_credentials)
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      <instance_profile_credentials>
      </instance_profile_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_ecs_credentials
    ENV["AWS_CONTAINER_CREDENTIALS_RELATIVE_URI"] = "/credential_provider_version/credentials?id=task_UUID"

    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    mock(Aws::ECSCredentials).new({}).returns(expected_credentials)
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      <instance_profile_credentials>
      </instance_profile_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)

    ENV["AWS_CONTAINER_CREDENTIALS_RELATIVE_URI"] = nil
  end

  def test_instance_profile_credentials_aws_iam_retries
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    mock(Aws::InstanceProfileCredentials).new({ retries: 10 }).returns(expected_credentials)
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      aws_iam_retries 10
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_shared_credentials
    expected_credentials = Aws::Credentials.new("test_key", "test_secret")
    mock(Aws::SharedCredentials).new({}).returns(expected_credentials)
    config = CONFIG_TIME_SLICE.split("\n").reject{|x| x =~ /.+aws_.+/}.join("\n")
    config += %[
      <shared_credentials>
      </shared_credentials>
    ]
    d = create_time_sliced_driver(config)
    assert_nothing_raised { d.run {} }
    client = d.instance.instance_variable_get(:@s3).client
    credentials = client.config.credentials
    assert_equal(expected_credentials, credentials)
  end

  def test_signature_version
    config = [CONFIG, 'signature_version s3'].join("\n")
    d = create_driver(config)

    signature_version = d.instance.instance_variable_get(:@signature_version)
    assert_equal("s3", signature_version)
  end

  def test_warn_for_delay
    setup_mocks(true)
    s3_local_file_path = "/tmp/s3-test.txt"
    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path)

    config = CONFIG_TIME_SLICE + 'warn_for_delay 1d'
    d = create_time_sliced_driver(config)

    delayed_time = event_time("2011-01-02 13:14:15 UTC")
    now = delayed_time.to_i + 86000 + 1
    d.instance.log.out.flush_logs = false
    Timecop.freeze(Time.at(now)) do
      d.run(default_tag: "test") do
        d.feed(delayed_time, {"a"=>1})
        d.feed(delayed_time, {"a"=>2})
      end
    end
    logs = d.instance.log.out.logs
    assert_true logs.any? {|log| log.include?('out_s3: delayed events were put') }
    d.instance.log.out.flush_logs = true
    d.instance.log.out.reset
    FileUtils.rm_f(s3_local_file_path)
  end

  def test_warn_for_delay_without_time_chunk_key
    setup_mocks(true)
    s3_local_file_path = "/tmp/s3-test.txt"
    setup_s3_object_mocks(s3_local_file_path: s3_local_file_path, s3path: "log/events/ts=/events_0-#{Socket.gethostname}.gz")

    config = %[
      aws_key_id test_key_id
      aws_sec_key test_sec_key
      s3_bucket test_bucket
      s3_object_key_format %{path}/events/ts=%{time_slice}/events_%{index}-%{hostname}.%{file_extension}
      path log
      utc
      check_bucket true
      check_object true
      warn_for_delay 1d
      <buffer tag>
        @type memory
      </buffer>
    ]
    d = create_time_sliced_driver(config)

    d.instance.log.out.flush_logs = false
    d.run(default_tag: "test") do
      d.feed(event_time("2011-01-02 13:14:15 UTC"), {"a"=>1})
    end
    logs = d.instance.log.out.logs
    assert_false logs.any? {|log| log.include?('got unrecoverable error') }
    assert_false logs.any? {|log| log.include?('out_s3: delayed events were put') }
    d.instance.log.out.flush_logs = true
    d.instance.log.out.reset
    FileUtils.rm_f(s3_local_file_path)
  end
end
