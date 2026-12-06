class CreateMultipleContents
  attr_accessor :lessons_to_create, :base_content

  def initialize(lessons_to_create, base_content)
    @lessons_to_create = lessons_to_create
    @base_content = base_content
  end

  def call
    create_multiple
  end

  private

  def create_multiple
    attachment_copies = snapshot_attachments(base_content.content_record)

    ActiveRecord::Base.transaction do
      lessons_to_create.each do |class_number|
        discipline_content = base_content.dup
        discipline_content.content_record = base_content.content_record.dup
        apply_attachment_copies(discipline_content.content_record, attachment_copies)
        discipline_content.class_number = class_number
        discipline_content.save
      end
    end
  end

  def snapshot_attachments(content_record)
    return [] if content_record.blank?

    content_record.content_record_attachments.reject(&:marked_for_destruction?).map do |attachment|
      file = attachment.attachment.file if attachment.attachment.present?
      if file.respond_to?(:rewind)
        file.rewind
      end
      file.binmode if file.respond_to?(:binmode)
      bytes = file&.read
      file.rewind if file.respond_to?(:rewind)

      {
        description: attachment.description,
        filename: file&.filename,
        content_type: file&.content_type,
        bytes: bytes
      }
    end
  end

  def apply_attachment_copies(content_record, copies)
    copies.each do |copy|
      clone = content_record.content_record_attachments.build(description: copy[:description])
      next if copy[:bytes].blank?

      io = StringIO.new(copy[:bytes])
      filename = copy[:filename].presence || 'anexo'
      io.define_singleton_method(:original_filename) { filename }
      io.define_singleton_method(:content_type) { copy[:content_type] } if copy[:content_type].present?
      clone.attachment = io
    end
  end
end
