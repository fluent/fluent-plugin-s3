module Fluent::Plugin
  class S3Output
    class LZMA2Compressor < Compressor
      S3Output.register_compressor('lzma2', self)

      config_param :command_parameter, :string, default: '-qf0'

      def configure(conf)
        super
        check_command('xz', 'LZMA2')
      end

      def ext
        'xz'.freeze
      end

      def content_type
        'application/x-xz'.freeze
      end

      def compress(chunk, tmp)
        w = Tempfile.new("chunk-xz-tmp")
        w.binmode
        chunk.write_to(w)
        w.close

        res = system "xz #{@command_parameter} -c #{escape_path(w.path)} > #{escape_path(tmp.path)}"
        raise "failed to execute xz command. status = #{$?}" unless res
      ensure
        w.close rescue nil
        w.unlink rescue nil
      end
    end
  end
end
