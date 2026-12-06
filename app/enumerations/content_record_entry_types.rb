# frozen_string_literal: true

class ContentRecordEntryTypes < EnumerateIt::Base
  associate_values regular: 'regular',
                   makeup: 'makeup',
                   extra_activity: 'extra_activity'

  sort_by :none
end
