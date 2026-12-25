# frozen_string_literal: true

require "json"

module RWS
  # A session's saved state, as the host keeps it: the box image, the packs of plain data beside it (each loaded only
  # when a turn uses one of its names), and the guest's own notes about them. All of it is the guest's bytes: the host
  # cuts it by the sizes in the first line and never reads it.
  Snapshot = Data.define(:image, :packs, :about) do
    # packs: { id => bytes }, about: a String
    def self.load(bytes)
      return new(image: bytes, packs: {}, about: nil) unless bytes.start_with?(Snapshot::MAGIC)

      line = bytes.byteslice(0, bytes.index("\n".b) || 0)
      head = JSON.parse(line.byteslice(Snapshot::MAGIC.bytesize..))
      at = line.bytesize + 1
      take = lambda do |size|
        raise ArgumentError, "a snapshot is cut off" unless size.is_a?(Integer) && size >= 0 && at + size <= bytes.bytesize

        bytes.byteslice(at, size).tap { at += size }
      end
      image = take.(head["image"])
      about = take.(head["about"]).force_encoding(Encoding::UTF_8)
      new(image: image, about: about, packs: head["packs"].to_h { |id, size| [id, take.(size)] })
    end

    # What to write, in parts, so that large packs are not copied.
    def parts
      return [image] if packs.empty? && about.nil?

      head = { "image" => image.bytesize, "about" => about.to_s.bytesize, "packs" => packs.map { |id, b| [id, b.bytesize] } }
      ["#{Snapshot::MAGIC}#{JSON.generate(head)}\n", image, about.to_s, *packs.values]
    end
  end
  Snapshot::MAGIC = "RWS2".b.freeze
end
