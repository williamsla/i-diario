# frozen_string_literal: true

class AllowBlankContentRecordAttachmentDescription < ActiveRecord::Migration[5.0]
  def change
    change_column_null :content_record_attachments, :description, true
  end
end
