module IeducarApi
  class AverageFormulas < Base
    def fetch(params = {})
      params.reverse_merge!(
        path: 'module/Api/Regra',
        resource: 'formulas-media',
        ignore_modified: true
      )

      super
    end
  end
end
