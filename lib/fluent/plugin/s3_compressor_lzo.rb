module Fluent::Plugin
  class S3Output
    class LZOCompressor < Compressor
      S3Output.register_compressor('lzo', self)

      config_param :command_parameter, :string, default: '-qf1'

      def configure(conf)
        super
        check_command('lzop', 'LZO')
      end

      def ext
        'lzo'.freeze
      end

      def content_type
        'application/x-lzop'.freeze
      end

      def compress(chunk, tmp)
        w = Tempfile.new("chunk-tmp")
        w.binmode
        chunk.write_to(w)
        w.close

        res = system "lzop #{@command_parameter} -c #{escape_path(w.path)} > #{escape_path(tmp.path)}"
        raise "failed to execute lzop command. status = #{$?}" unless res
      ensure
        w.close rescue nil
        w.unlink rescue nil
      end
    end
  end
end
